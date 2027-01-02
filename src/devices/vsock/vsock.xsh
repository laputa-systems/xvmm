##! A virtio socket device over Unix sockets below one host path.

use contracts.device
use contracts.errors
use contracts.machine
use memory.guest
use virtio.queue.ring

## The virtio device type.
export const TYPE = 19
## How many queues the driver finds.
export const QUEUES = 3

const CAPACITY = 65536
const MAX_CONNECTIONS = 16
const MAX_PACKETS = 64
const HEADER = 44
const WRAP = 4294967296
const TRANSPORT_RESET = 0

## The host connection's handshake state.
export enum Phase { Established, ReadingRequest, AwaitingResponse, Cancelled, PeerClosed }

## An operation carried by a virtio socket packet.
export enum Operation { Request, Response, Reset, Shutdown, Data, CreditUpdate, CreditRequest, Unknown(Int) }

## A stream between a guest port and a host socket, with its flow control.
export type Connection = {
  guest_port: Int,
  host_port: Int,
  fd: Int,
  outgoing: Bytes = b"",
  peer_credit: Int = 0,
  sent: Int = 0,
  forwarded: Int = 0,
  peer_forwarded: Int = 0,
  credit_requested: Bool = false,
  phase: Phase = Established,
  incoming: Bytes = b"",
  reply: Bytes = b"",
  shutdown: Int = 0,
  write_shutdown: Bool = false,
  advertised: Int = 0,
}

## A packet awaiting a guest buffer.
export type Packet = {host_port: Int, guest_port: Int, kind: Operation, flags: Int = 0, data: Bytes = b"", forwarded: Int = 0}

## The listener and its connections. reset_event marks a restored device whose
## event queue must carry the transport reset event; event_ack is set once the
## event is published until the guest notifies the event queue, holding back
## guest receive buffers.
export type Vsock = {settings: machine.Vsock, listener: Int, connections: List[Connection] = [], pending: List[Packet] = [], next_port: Int = 1073741824, spare: Int = -1, reset_event: Bool = false, event_ack: Bool = false}

## The device after serving its queues, and the queues whose driver wants an interrupt.
export type Served = {device: Vsock, queues: List[ring.Queue], interrupts: List[Int]}

## Opens the host side of the device. Nothing the guest does can open more.
export proc open(settings: machine.Vsock) -> Result[Vsock, Error] {
  if settings.guest_cid < 3 or settings.guest_cid >= WRAP { return Err(errors.VmmError.Invalid("invalid guest CID")) }
  let listener = unix.listen_stream(settings.path)?
  let spare = match unix.duplicate_fd(listener) {
    Ok(fd) => fd
    Err(problem) => {
      var cleanup: List[Error] = []
      if let Err(failure) = unix.close_fd(listener) { cleanup += [failure] }
      if let Err(failure) = settings.path.remove() { cleanup += [failure] }
      if cleanup.is_empty() { return Err(problem) }
      return Err(errors.VmmError.Host(errors.combined(problem, cleanup)), cause: problem)
    }
  }
  Ok(Vsock(settings:, listener:, spare:))
}

## The feature bits the device offers, without VIRTIO_F_VERSION_1.
export pure features(_device: Vsock) -> Int { 0 }

## The device configuration space.
export pure configuration(device: Vsock) -> Bytes {
  bytes.concat([bytes.pack_le(device.settings.guest_cid, 4) ?? b"", b"\x00\x00\x00\x00"])
}

pure number(operation: Operation) -> Int {
  match operation { Request => 1, Response => 2, Reset => 3, Shutdown => 4, Data => 5, CreditUpdate => 6, CreditRequest => 7, Unknown(value) => value }
}

pure operation(value: Int) -> Operation {
  match value { 1 => Request, 2 => Response, 3 => Reset, 4 => Shutdown, 5 => Data, 6 => CreditUpdate, 7 => CreditRequest, else => Unknown(value) }
}

pure encode(device: Vsock, packet: Packet) -> Result[Bytes, Error] {
  Ok(bytes.concat([
    bytes.pack_le(2, 8)?, bytes.pack_le(device.settings.guest_cid, 8)?, bytes.pack_le(packet.host_port, 4)?,
    bytes.pack_le(packet.guest_port, 4)?, bytes.pack_le(packet.data.len(), 4)?, bytes.pack_le(1, 2)?,
    bytes.pack_le(number(packet.kind), 2)?, bytes.pack_le(packet.flags, 4)?, bytes.pack_le(CAPACITY, 4)?,
    bytes.pack_le(packet.forwarded % WRAP, 4)?, packet.data,
  ]))
}

pure put(device: Vsock, connection: Connection) -> Vsock {
  {...device, connections: [if item.fd == connection.fd { connection } else { item } for item in device.connections]}
}

proc drop(device: Vsock, connection: Connection) -> Result[Vsock, Error] {
  if connection.fd >= 0 { unix.close_fd(connection.fd)? }
  Ok({...device, connections: [item for item in device.connections if if connection.fd >= 0 { item.fd != connection.fd } else { item.guest_port != connection.guest_port or item.host_port != connection.host_port }]})
}

proc cancel(device: Vsock, connection: Connection) -> Result[Vsock, Error] {
  unix.close_fd(connection.fd)?
  let cancelled = {...connection, fd: -1, phase: Cancelled, incoming: b""}
  Ok({...device, connections: [if item.fd == connection.fd { cancelled } else { item } for item in device.connections]})
}

pure reclaimable(device: Vsock, connection: Connection) -> Bool {
  if !connection.outgoing.is_empty() or !connection.reply.is_empty() { return false }
  if connection.phase == Cancelled { return true }
  if connection.phase != PeerClosed { return false }
  for packet in device.pending {
    if packet.guest_port == connection.guest_port and packet.host_port == connection.host_port { return false }
  }
  true
}

proc reclaim(device: Vsock) -> Result[Vsock, Error] {
  if device.connections.len() < MAX_CONNECTIONS { return Ok(device) }
  for connection in device.connections {
    if reclaimable(device, connection) {
      let cleaned = {...device, pending: [packet for packet in device.pending if packet.guest_port != connection.guest_port or packet.host_port != connection.host_port]}
      return drop(cleaned, connection)
    }
  }
  Ok(device)
}

pure enqueue(device: Vsock, connection: Connection, kind: Operation, flags = 0, data = b"") -> Vsock {
  {...device, pending: [@device.pending, Packet(host_port: connection.host_port, guest_port: connection.guest_port, kind:, flags:, data:, forwarded: connection.forwarded)]}
}

pure room(connection: Connection) -> Int {
  let in_flight = (connection.sent - connection.peer_forwarded + WRAP) % WRAP
  if in_flight >= connection.peer_credit { 0 } else { connection.peer_credit - in_flight }
}

pure buffered(device: Vsock, connection: Connection) -> Vsock {
  if connection.phase != Established or connection.shutdown.bit_and(1) != 0 or connection.incoming.is_empty() or device.pending.len() + 2 > MAX_PACKETS { return device }
  let available = room(connection)
  let length = if connection.incoming.len() < available { connection.incoming.len() } else { available }
  if length == 0 {
    if connection.credit_requested { return device }
    let asked = {...connection, credit_requested: true}
    return enqueue(put(device, asked), asked, CreditRequest)
  }
  let data = connection.incoming[..length]
  let next = {...connection, incoming: connection.incoming[length..], sent: (connection.sent + length) % WRAP}
  var updated = enqueue(put(device, next), next, Data, data:)
  if room(next) == 0 {
    let asked = {...next, credit_requested: true}
    updated = enqueue(put(updated, asked), asked, CreditRequest)
  }
  updated
}

proc flush(device: Vsock, connection: Connection) -> Result[Vsock, Error] {
  var current = connection
  let exhausted = (current.forwarded + current.outgoing.len() - current.advertised + WRAP) % WRAP >= CAPACITY
  while !current.reply.is_empty() {
    match unix.write_fd(current.fd, current.reply) {
      Ok(n) => {
        if n <= 0 { return Ok(enqueue(drop(device, current)?, current, Reset)) }
        current = {...current, reply: current.reply[n..]}
      }
      Err(problem) => {
        if problem.errno == 11 or problem.errno == 35 { return Ok(put(device, current)) }
        return Ok(enqueue(drop(device, current)?, current, Reset))
      }
    }
  }
  while !current.outgoing.is_empty() {
    match unix.write_fd(current.fd, current.outgoing) {
      Ok(n) => {
        if n <= 0 { return Ok(enqueue(drop(device, current)?, current, Reset)) }
        current = {...current, outgoing: current.outgoing[n..], forwarded: (current.forwarded + n) % WRAP}
      }
      Err(problem) => {
        if problem.errno == 11 or problem.errno == 35 { break }
        return Ok(enqueue(drop(device, current)?, current, Reset))
      }
    }
  }
  if current.outgoing.is_empty() and current.shutdown == 3 { return Ok(enqueue(drop(device, current)?, current, Reset)) }
  if current.outgoing.is_empty() and current.shutdown.bit_and(2) != 0 and !current.write_shutdown {
    if let Err(_) = linux.shutdown(current.fd, linux.net_constants().SHUT_WR) { return Ok(enqueue(drop(device, current)?, current, Reset)) }
    current = {...current, write_shutdown: true}
  }
  if exhausted and current.forwarded != current.advertised {
    current = {...current, advertised: current.forwarded}
    return Ok(enqueue(put(device, current), current, CreditUpdate))
  }
  Ok(put(device, current))
}

proc transmit(device: Vsock, data: Bytes) -> Result[Vsock, Error] {
  return Ok(device) if data.len() < HEADER
  let target = bytes.unpack_signed(data, 8, 8, "little")?
  let guest_port = bytes.unpack_le(data, 4, offset: 16)?
  let host_port = bytes.unpack_le(data, 4, offset: 20)?
  let length = bytes.unpack_le(data, 4, offset: 24)?
  let socket_type = bytes.unpack_le(data, 2, offset: 28)?
  let kind = operation(bytes.unpack_le(data, 2, offset: 30)?)
  let flags = bytes.unpack_le(data, 4, offset: 32)?
  let credit = bytes.unpack_le(data, 4, offset: 36)?
  let forwarded = bytes.unpack_le(data, 4, offset: 40)?
  return Ok(device) if length > data.len() - HEADER
  let placeholder = Connection(guest_port:, host_port:, fd: -1)
  if socket_type != 1 { return Ok(enqueue(device, placeholder, Reset)) }
  return Ok(device) if target != 2
  var found: Connection? = null
  for item in device.connections { if item.guest_port == guest_port and item.host_port == host_port { found = item } }
  if let item = found {
    var current = {...item, peer_credit: credit, peer_forwarded: forwarded, credit_requested: false}
    if current.phase == ReadingRequest { return Ok(enqueue(device, placeholder, Reset)) }
    if kind == Reset {
      let cleaned = {...device, pending: [packet for packet in device.pending if packet.guest_port != current.guest_port or packet.host_port != current.host_port]}
      return drop(cleaned, current)
    }
    if kind == Response and current.phase == Cancelled { return Ok(enqueue(drop(device, current)?, current, Reset)) }
    if current.phase == PeerClosed or current.phase == Cancelled { return Ok(device) }
    if kind == Response and current.phase == AwaitingResponse {
      current = {...current, phase: Established, reply: bytes.from_text(f"OK {current.host_port}\n")}
      var next = flush(put(device, current), current)?
      var alive = false
      for item in next.connections { if item.fd == current.fd { current = item; alive = true } }
      if !alive { return Ok(next) }
      return Ok(buffered(next, current))
    }
    if current.phase != Established and kind != CreditRequest { return Ok(buffered(put(device, current), current)) }
    if kind == Data {
      if current.shutdown.bit_and(2) != 0 { return Ok(enqueue(drop(device, current)?, current, Reset)) }
      if length > CAPACITY - current.outgoing.len() { return Ok(enqueue(drop(device, current)?, current, Reset)) }
      current = {...current, outgoing: bytes.concat([current.outgoing, data[HEADER..HEADER + length]])}
      let next = flush(put(device, current), current)?
      for item in next.connections { if item.fd == current.fd { return Ok(buffered(next, item)) } }
      return Ok(next)
    }
    if kind == CreditRequest {
      current = {...current, advertised: current.forwarded}
      let next = enqueue(put(device, current), current, CreditUpdate)
      return Ok(buffered(next, current))
    }
    if kind == Shutdown {
      let shutdown = current.shutdown.bit_or(flags.bit_and(3))
      if shutdown.bit_and(1) != 0 and current.shutdown.bit_and(1) == 0 {
        # Reading stops here either way. macOS has no such call in the runtime.
        let _ = linux.shutdown(current.fd, linux.net_constants().SHUT_RD)
        current = {...current, incoming: b""}
      }
      current = {...current, shutdown}
      let next = flush(put(device, current), current)?
      for item in next.connections { if item.fd == current.fd { return Ok(buffered(next, item)) } }
      return Ok(next)
    }
    return Ok(buffered(put(device, current), current))
  }
  if kind != Request {
    let cleaned = if kind == Reset { {...device, pending: [packet for packet in device.pending if packet.guest_port != guest_port or packet.host_port != host_port]} } else { device }
    return Ok(enqueue(cleaned, placeholder, Reset))
  }
  let available = reclaim(device)?
  if available.connections.len() >= MAX_CONNECTIONS { return Ok(enqueue(available, placeholder, Reset)) }
  let destination = fp"{device.settings.path}_{host_port}"
  match unix.connect_stream(destination, 0ms) {
    Ok(fd) => {
      let current = Connection(guest_port:, host_port:, fd:, peer_credit: credit, peer_forwarded: forwarded)
      Ok(enqueue({...available, connections: [@available.connections, current]}, current, Response))
    }
    Err(_) => Ok(enqueue(available, placeholder, Reset))
  }
}

proc drain(device: Vsock, queues: List[ring.Queue], ram: guest.Memory, budget: Int) -> Result[Served, Error] {
  var current = device
  var rx = queues[0]
  if !rx.ready or current.event_ack { return Ok(Served(device: current, queues:, interrupts: [])) }
  for connection in current.connections { current = buffered(current, connection) }
  var count = 0
  while !current.pending.is_empty() and rx.ready and count < budget {
    let taken = match ring.take(rx, ram) { Ok(value) => value, Err(_) => { break } }
    guard let chain = taken.chain else { break }
    rx = taken.queue
    count += 1
    var capacity = 0
    var valid = chain.terminated
    for buffer in chain.buffers {
      if !buffer.writable { valid = false }
      capacity += buffer.length
    }
    let packet = current.pending[0]
    let room = if capacity > HEADER { capacity - HEADER } else { 0 }
    let length = if packet.data.len() < room { packet.data.len() } else { room }
    if !packet.data.is_empty() and length == 0 { valid = false }
    let data = encode(current, {...packet, data: packet.data[..length]})?
    let written = if valid { if let Ok(_) = ring.write(chain, ram, 0, data) { data.len() } else { 0 } } else { 0 }
    rx = ring.finish(rx, ram, chain, written)?
    if written > 0 {
      current = {...current, connections: [if item.guest_port == packet.guest_port and item.host_port == packet.host_port { {...item, advertised: packet.forwarded} } else { item } for item in current.connections]}
      if length < packet.data.len() {
        current = {...current, pending: [{...packet, data: packet.data[length..]}, @current.pending[1..]]}
      } else { current = {...current, pending: current.pending[1..]} }
      for connection in current.connections { current = buffered(current, connection) }
    }
  }
  let settled = ring.settle(rx, ram)?
  Ok(Served(device: current, queues: [settled.queue, queues[1], queues[2]], interrupts: if settled.interrupt { [0] } else { [] }))
}

proc serve_transmit(device: Vsock, queues: List[ring.Queue], ram: guest.Memory, rx_budget: Int, tx_budget: Int) -> Result[Served, Error] {
  var current = device
  var tx = queues[1]
  if !tx.ready { return drain(device, queues, ram, rx_budget) }
  var count = 0
  while tx.ready and current.pending.len() + 2 <= MAX_PACKETS and count < tx_budget {
    let taken = match ring.take(tx, ram) { Ok(value) => value, Err(_) => { break } }
    guard let chain = taken.chain else { break }
    tx = taken.queue
    count += 1
    var valid = chain.terminated
    for buffer in chain.buffers { if buffer.writable { valid = false } }
    if valid { if let Ok(data) = ring.read(chain, ram, 0, HEADER + CAPACITY) { current = transmit(current, data)? } }
    tx = ring.finish(tx, ram, chain, 0)?
  }
  let settled = ring.settle(tx, ram)?
  let served = drain(current, [queues[0], settled.queue, queues[2]], ram, rx_budget)?
  Ok({...served, interrupts: [@served.interrupts, @(if settled.interrupt { [1] } else { [] })]})
}

## Marks a restored device to publish a transport reset event on its event
## queue once a guest buffer is available.
export pure transport_reset(device: Vsock) -> Vsock { {...device, reset_event: true} }

proc serve_event(device: Vsock, queues: List[ring.Queue], ram: guest.Memory) -> Result[Served, Error] {
  if !device.reset_event or !queues[2].ready { return Ok(Served(device:, queues:, interrupts: [])) }
  let taken = match ring.take(queues[2], ram) { Ok(value) => value, Err(_) => { return Ok(Served(device:, queues:, interrupts: [])) } }
  guard let chain = taken.chain else { return Ok(Served(device:, queues:, interrupts: [])) }
  var valid = chain.terminated
  var capacity = 0
  var representable = true
  for buffer in chain.buffers {
    if !buffer.writable { valid = false }
    if buffer.length > 4294967295 - capacity { representable = false } else { capacity += buffer.length }
  }
  if valid and representable and capacity >= 4 {
    let event = bytes.pack_le(TRANSPORT_RESET, 4)?
    let written = match ring.write(chain, ram, 0, event) { Ok(_) => capacity, Err(_) => 0 }
    let finished = ring.finish(taken.queue, ram, chain, written)?
    let settled = ring.settle(finished, ram)?
    let done = if written == capacity { {...device, reset_event: false, event_ack: true} } else { device }
    return Ok(Served(device: done, queues: [queues[0], queues[1], settled.queue], interrupts: if written == capacity or settled.interrupt { [2] } else { [] }))
  }
  let finished = ring.finish(taken.queue, ram, chain, 0)?
  let settled = ring.settle(finished, ram)?
  Ok(Served(device:, queues: [queues[0], queues[1], settled.queue], interrupts: if settled.interrupt { [2] } else { [] }))
}

## Serves the requests of a queue the driver notified. The guest cannot make
## this fail: a request it got wrong is answered or left in the queue. scheduled
## marks service the board scheduled itself, not a guest notification: only a
## guest event-queue notification acknowledges a published reset.
export proc notify(device: Vsock, queues: List[ring.Queue], ram: guest.Memory, index: Int, scheduled: Bool = false) -> Result[Served, Error] {
  let cleared = if index == 2 and device.event_ack and !scheduled { {...device, event_ack: false} } else { device }
  let event = serve_event(cleared, queues, ram)?
  let held = event.queues
  var served = if index == 1 { Served(device: event.device, queues: held, interrupts: []) } else { drain(event.device, held, ram, held[0].size)? }
  var interrupts = [@event.interrupts, @served.interrupts]
  if index != 0 and index != 1 { return Ok({...served, interrupts}) }
  var received = (served.queues[0].next_available - held[0].next_available + 65536) % 65536
  var transmitted = 0
  while served.queues[1].ready and transmitted < held[1].size {
    let before = served.queues
    let next = serve_transmit(served.device, before, ram, held[0].size - received, held[1].size - transmitted)?
    let rx = (next.queues[0].next_available - before[0].next_available + 65536) % 65536
    let tx = (next.queues[1].next_available - before[1].next_available + 65536) % 65536
    received += rx
    transmitted += tx
    served = {...next, interrupts: [@served.interrupts, @next.interrupts]}
    if rx == 0 and tx == 0 { break }
  }
  Ok({...served, interrupts: [@interrupts, @served.interrupts]})
}

## The host descriptors that can give the device work now.
export pure interests(device: Vsock, _queues: List[ring.Queue]) -> List[device.Interest] {
  var entries: List[device.Interest] = []
  var can_accept = device.connections.len() < MAX_CONNECTIONS
  for connection in device.connections { if reclaimable(device, connection) { can_accept = true } }
  if can_accept { entries += [device.Interest(fd: device.listener, events: ["readable"])] }
  for connection in device.connections {
    var events: List[Str] = []
    let can_read = connection.phase == Established and connection.incoming.is_empty() and connection.shutdown.bit_and(1) == 0 and (room(connection) > 0 or !connection.credit_requested)
    if connection.phase == AwaitingResponse or ((connection.phase == ReadingRequest or can_read) and device.pending.len() + 2 <= MAX_PACKETS) { events += ["readable"] }
    if (!connection.outgoing.is_empty() or !connection.reply.is_empty()) and device.pending.len() < MAX_PACKETS { events += ["writable"] }
    if !events.is_empty() { entries += [device.Interest(fd: connection.fd, events:)] }
  }
  entries
}

## Serves a host descriptor of interests that became ready.
export proc ready(device: Vsock, queues: List[ring.Queue], ram: guest.Memory, fd: Int, events: List[Str]) -> Result[Served, Error] {
  if fd == device.listener {
    let device = reclaim(device)?
    if device.connections.len() >= MAX_CONNECTIONS { return notify(device, queues, ram, 0) }
    match unix.accept_stream(fd, 0ms) {
      Ok(client) => {
        var port = device.next_port
        for _ in range(MAX_CONNECTIONS + 1) {
          var used = false
          for item in device.connections { if item.host_port == port { used = true } }
          if !used { break }
          port = (port + 1) % WRAP
        }
        let connection = Connection(guest_port: 0, host_port: port, fd: client, phase: ReadingRequest)
        return notify({...device, connections: [@device.connections, connection], next_port: (port + 1) % WRAP}, queues, ram, 0)
      }
      Err(problem) => {
        if problem.errno == 24 and device.spare >= 0 {
          var cleanup: List[Error] = []
          if let Err(failure) = unix.close_fd(device.spare) { cleanup += [failure] }
          let refused = unix.accept_stream(fd, 0ms)
          if let Ok(client) = refused {
            if let Err(failure) = unix.close_fd(client) { cleanup += [failure] }
          }
          let renewed = unix.duplicate_fd(fd)
          var failure: Error? = null
          if let Err(problem) = refused { failure = problem }
          if let Err(problem) = renewed { cleanup += [problem] }
          if failure == null and !cleanup.is_empty() {
            failure = cleanup[0]
            cleanup = cleanup[1..]
          }
          if let first = failure {
            if let Ok(spare) = renewed {
              if let Err(closed) = unix.close_fd(spare) { cleanup += [closed] }
            }
            if cleanup.is_empty() { return Err(first) }
            return Err(errors.VmmError.Host(errors.combined(first, cleanup)), cause: first)
          }
          if let Ok(spare) = renewed { return notify({...device, spare}, queues, ram, 0) }
        }
        if problem.errno != 11 and problem.errno != 35 and problem.errno != 110 and problem.errno != 60 { return Err(problem) }
      }
    }
    return notify(device, queues, ram, 0)
  }
  var current = device
  for connection in device.connections {
    if connection.fd != fd { continue }
    var live = connection
    # macOS reports only a hangup once the peer has closed, and writing finds that out.
    if "writable" in events or ("hangup" in events and "readable" not in events) {
      current = flush(current, live)?
      var found = false
      for item in current.connections { if item.fd == fd { live = item; found = true } }
      if !found { continue }
    }
    if current.pending.len() + 2 > MAX_PACKETS and live.phase != AwaitingResponse { continue }
    if "readable" in events and (live.phase == ReadingRequest or live.phase == AwaitingResponse) {
      let limit = if live.phase == ReadingRequest { 128 } else { CAPACITY + 1 }
      match unix.read_fd(fd, limit - live.incoming.len()) {
        Ok(data) => {
          if data.is_empty() {
            if live.phase == AwaitingResponse {
              current = cancel(current, live)?
            } else { current = drop(current, live)? }
          } else if live.phase == ReadingRequest {
            let incoming = bytes.concat([live.incoming, data])
            if let end = incoming.find(b"\n") {
              let line = incoming[..end].utf8() ?? ""
              let port = if line.starts_with("CONNECT ") { line[8..].parse_int() ?? -1 } else { -1 }
              if port < 0 or port >= WRAP {
                current = drop(current, live)?
              } else {
                var duplicate = false
                for item in current.connections { if item.fd != live.fd and item.guest_port == port and item.host_port == live.host_port { duplicate = true } }
                if duplicate { current = drop(current, live)? } else {
                  let next = {...live, guest_port: port, phase: AwaitingResponse, incoming: incoming[end + 1..]}
                  current = enqueue(put(current, next), next, Request)
                }
              }
            } else if incoming.len() >= 128 {
              current = drop(current, live)?
            } else {
              current = put(current, {...live, incoming})
            }
          } else if live.incoming.len() + data.len() > CAPACITY {
            current = cancel(current, live)?
          } else {
            let incoming = bytes.concat([live.incoming, data])
            current = put(current, {...live, incoming})
          }
        }
        Err(problem) => {
          if problem.errno != 11 and problem.errno != 35 {
            if live.phase == AwaitingResponse { current = cancel(current, live)? } else { current = drop(current, live)? }
          }
        }
      }
      continue
    }
    if live.shutdown.bit_and(1) != 0 or !live.incoming.is_empty() { continue }
    if "readable" in events and live.phase == Established and room(live) == 0 and !live.credit_requested {
      let asked = {...live, credit_requested: true}
      current = enqueue(put(current, asked), asked, CreditRequest)
      continue
    }
    if "readable" in events and live.phase == Established and room(live) > 0 {
      let length = if room(live) < 4096 { room(live) } else { 4096 }
      match unix.read_fd(fd, length) {
        Ok(data) => {
          if data.is_empty() {
            current = put(current, {...live, phase: PeerClosed})
            current = enqueue(current, live, Shutdown, flags: 3)
          } else {
            let next = {...live, sent: (live.sent + data.len()) % WRAP}
            current = enqueue(put(current, next), next, Data, data:)
            if room(next) == 0 {
              let asked = {...next, credit_requested: true}
              current = enqueue(put(current, asked), asked, CreditRequest)
            }
          }
        }
        Err(problem) => {
          if problem.errno != 11 and problem.errno != 35 { current = enqueue(drop(current, live)?, live, Reset) }
        }
      }
    }
  }
  notify(current, queues, ram, 0)
}

## Ends every transfer and returns the device as opened.
export proc reset(device: Vsock) -> Result[Vsock, Error] {
  var failure: Error? = null
  for connection in device.connections {
    if connection.fd >= 0 {
      if let Err(problem) = unix.close_fd(connection.fd) { if failure == null { failure = problem } }
    }
  }
  if let problem = failure { return Err(problem) }
  Ok({...device, connections: [], pending: [], reset_event: false, event_ack: false})
}

## Releases every host resource.
export proc close(device: Vsock) -> Result[Unit, Error] {
  var failure: Error? = null
  if let Err(problem) = reset(device) { failure = problem }
  if let Err(problem) = unix.close_fd(device.listener) { if failure == null { failure = problem } }
  if device.spare >= 0 {
    if let Err(problem) = unix.close_fd(device.spare) { if failure == null { failure = problem } }
  }
  if let Err(problem) = device.settings.path.remove() { if failure == null { failure = problem } }
  if let problem = failure { return Err(problem) }
  Ok(())
}
