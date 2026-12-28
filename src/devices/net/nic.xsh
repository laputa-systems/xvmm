##! A virtio network device over a TAP interface the operator named.

use contracts.device
use contracts.errors
use contracts.machine
use memory.guest
use virtio.queue.ring

## The virtio device type.
export const TYPE = 1
## How many queues the driver finds.
export const QUEUES = 2

## An open interface. received holds a frame the guest has no buffer for yet.
## Activation latches the negotiated features until reset.
export type Nic = {interface: machine.NetworkInterface, tap: Int, received: Bytes = b"", accepted: Int? = null, pending_tx: Bytes = b"", pending_chain: ring.Chain? = null, tx_stopped: Bool = false, rx_stopped: Bool = false, rx_chains: List[ring.Chain] = []}

## The device after serving its queues, and the queues whose driver wants an interrupt.
export type Served = {device: Nic, queues: List[ring.Queue], interrupts: List[Int]}

## Opens the host side of the device. Nothing the guest does can open more.
export proc open(configuration: machine.NetworkInterface) -> Result[Nic, Error] {
  let name = bytes.from_text(configuration.tap)
  if name.is_empty() or name.len() >= 16 or name.find(b"\x00") != null or name.find(b"%") != null { return Err(errors.VmmError.Invalid("TAP interface name")) }
  if 12 in linux.privileges()?.effective { return Err(errors.VmmError.Unsupported("TAP attachment requires no CAP_NET_ADMIN")) }
  let constants = linux.net_constants()
  let socket = linux.socket(constants.AF_INET, constants.SOCK_DGRAM)?
  let request = bytes.concat([name, bytes.zero(16 - name.len())?, bytes.zero(24)?])
  let present = linux.ioctl(socket, constants.SIOCGIFINDEX, request, 40)
  let missing = match present {
    Ok(value) => match unix.close_fd(socket) {
      Ok(_) => null
      Err(problem) => problem
    }
    Err(problem) => {
      if let Err(cleanup) = unix.close_fd(socket) {
        return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem)
      }
      problem
    }
  }
  if let problem = missing { return Err(problem) }
  let fd = unix.open_fd(p"/dev/net/tun", write: true, nonblock: true)?
  let attempt = try {
    let request = bytes.concat([name, bytes.zero(16 - name.len())?, bytes.pack_le(20482, 2)?, bytes.zero(22)?])
    let constants = linux.net_constants()
    let _ = linux.ioctl(fd, constants.TUNSETIFF, request, 0)?
    let _ = linux.ioctl(fd, constants.TUNSETVNETHDRSZ, bytes.pack_le(12, 4)?, 0)?
  }
  if let Err(problem) = attempt {
    if let Err(cleanup) = unix.close_fd(fd) {
      return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem)
    }
    return Err(problem)
  }
  Ok(Nic(interface: configuration, tap: fd))
}

## Configure TAP before advertising readiness, even when no offloads were selected.
export proc activate(device: Nic, accepted: Int) -> Result[Nic, Error] {
  var flags = 0
  if accepted.bit_and(2) != 0 { flags += 1 }
  if accepted.bit_and(128) != 0 { flags += 2 }
  if accepted.bit_and(256) != 0 { flags += 4 }
  if accepted.bit_and(1024) != 0 { flags += 16 }
  let _ = linux.ioctl(device.tap, linux.net_constants().TUNSETOFFLOAD, bytes.pack_le(flags, 4)?, 0)?
  Ok({...device, accepted})
}

## The feature bits the device offers, without VIRTIO_F_VERSION_1.
export pure features(device: Nic) -> Int { if device.interface.mac == null { 536927619 } else { 536927651 } }

## The device configuration space.
export pure configuration(device: Nic) -> Bytes { device.interface.mac ?? b"\x00\x00\x00\x00\x00\x00" }

pure capacity(chain: ring.Chain, ram: guest.Memory) -> Int {
  if !chain.terminated { return 0 }
  var size = 0
  for buffer in chain.buffers {
    let probe = if buffer.length == 0 { 1 } else { buffer.length }
    if !buffer.writable or guest.locate(ram.ranges, buffer.address, probe) is Err(_) { return 0 }
    if buffer.length > 4294967295 - size { return 0 }
    size += buffer.length
  }
  size
}

type RxWork = {queue: ring.Queue, chains: List[ring.Chain], surplus: List[ring.Chain], rejected: List[ring.Chain], total: Int, held: Int, covered: Bool, done: Bool}

# The descriptors a list of chains occupies in the current queue.
pure held(chain_list: List[ring.Chain]) -> Int {
  var count = 0
  for chain in chain_list { count += chain.buffers.len() }
  count
}

# Publishes what the receive call has gathered so far: a covered frame with the
# rejected chains staged before it, an uncovered frame whose chains fill the
# queue with every chain completed at length zero, or the rejected chains alone
# so progress is visible.
proc flush_rx(work: RxWork, device: Nic, ram: guest.Memory) -> Result[RxWork, Error] {
  if !work.done and work.chains.len() > 0 {
    if work.covered {
      let received = device.received
      let limit = if work.total < received.len() { work.total } else { received.len() }
      let frame = bytes.concat([received[0..10], bytes.pack_le(work.chains.len(), 2)?, received[12..limit]])
      var at = 0
      var completed: List[ring.Completed] = [ring.Completed(chain:, written: 0) for chain in work.rejected]
      for chain in work.chains {
        let remaining = frame.len() - at
        let size = capacity(chain, ram)
        let count = if size < remaining { size } else { remaining }
        ring.write(chain, ram, 0, frame[at..at + count])?
        completed += [ring.Completed(chain:, written: count)]
        at += count
      }
      let queue = ring.finish_all(work.queue, ram, completed)?
      return Ok(RxWork(queue:, chains: [], surplus: work.surplus, rejected: [], total: 0, held: held(work.surplus), covered: false, done: true))
    }
    if work.chains.len() + work.rejected.len() >= work.queue.size or work.held >= work.queue.size {
      let completed = [ring.Completed(chain:, written: 0) for chain in [@work.rejected, @work.chains]]
      let queue = ring.finish_all(work.queue, ram, completed)?
      return Ok(RxWork(queue:, chains: [], surplus: work.surplus, rejected: [], total: 0, held: held(work.surplus), covered: false, done: true))
    }
  }
  if work.rejected.len() > 0 {
    let queue = ring.finish_all(work.queue, ram, [ring.Completed(chain:, written: 0) for chain in work.rejected])?
    return Ok({...work, queue: queue, rejected: []})
  }
  work
}

proc receive(device: Nic, queues: List[ring.Queue], ram: guest.Memory) -> Result[Served, Error] {
  if queues.len() != QUEUES or device.received.is_empty() or device.rx_stopped { return Ok(Served(device:, queues:, interrupts: [])) }
  var queue = queues[0]
  if !queue.ready { return Ok(Served(device:, queues:, interrupts: [])) }
  var current = device
  if current.rx_chains.len() > queue.size {
    return Ok(Served(device: {...current, rx_stopped: true}, queues:, interrupts: []))
  }
  var retained = 0
  for chain in current.rx_chains {
    if chain.head < 0 or chain.head >= queue.size {
      return Ok(Served(device: {...current, rx_stopped: true}, queues:, interrupts: []))
    }
    retained += chain.buffers.len()
  }
  if retained > queue.size { return Ok(Served(device: {...current, rx_stopped: true}, queues:, interrupts: [])) }
  let accepted = device.accepted ?? 0
  let merge = accepted.bit_and(32768) != 0
  let minimum = if merge { 12 } else if accepted.bit_and(1408) != 0 { 65562 } else { 1526 }
  var chains: List[ring.Chain] = []
  var surplus: List[ring.Chain] = []
  var total = 0
  var aggregate = 0
  var descriptors = 0
  var covered = false
  for chain in current.rx_chains {
    let size = capacity(chain, ram)
    descriptors += chain.buffers.len()
    if size > 4294967295 - aggregate {
      return Ok(Served(device: {...current, rx_stopped: true}, queues:, interrupts: []))
    }
    aggregate += size
    if covered {
      surplus += [chain]
    } else {
      chains += [chain]
      total += size
      covered = total >= current.received.len() or !merge
    }
  }
  var work = RxWork(queue:, chains:, surplus:, rejected: [], total:, held: descriptors, covered:, done: false)
  for _ in range(queue.size) {
    if work.chains.len() + work.rejected.len() >= work.queue.size or (!work.done and !work.covered and work.held >= work.queue.size) {
      work = flush_rx(work, current, ram)?
    }
    let taken = match ring.take(work.queue, ram) {
      Ok(value) => value
      Err(_) => { current = {...current, rx_stopped: true}; break }
    }
    work = {...work, queue: taken.queue}
    guard let chain = taken.chain else { break }
    let size = capacity(chain, ram)
    if size < minimum or size > 4294967295 - aggregate {
      work = {...work, rejected: [@work.rejected, chain]}
    } else if work.done or work.covered {
      if work.chains.len() + work.surplus.len() + work.rejected.len() >= queue.size or chain.buffers.len() > queue.size - work.held {
        work = {...work, rejected: [@work.rejected, chain]}
      } else {
        aggregate += size
        work = {...work, surplus: [@work.surplus, chain], held: work.held + chain.buffers.len()}
      }
    } else if chain.buffers.len() > queue.size - work.held {
      work = {...work, rejected: [@work.rejected, chain]}
    } else {
      aggregate += size
      work = {...work, chains: [@work.chains, chain], total: work.total + size, held: work.held + chain.buffers.len()}
      work = {...work, covered: work.total >= current.received.len() or !merge}
    }
  }
  work = flush_rx(work, current, ram)?
  current = {...current, received: if work.done { b"" } else { current.received }, rx_chains: [@work.chains, @work.surplus]}
  let settled = ring.settle(work.queue, ram)?
  Ok(Served(device: current, queues: [settled.queue, queues[1]], interrupts: if settled.interrupt { [0] } else { [] }))
}

## Serves the requests of a queue the driver notified. The guest cannot make
## this fail: a request it got wrong is answered or left in the queue.
export proc notify(device: Nic, queues: List[ring.Queue], ram: guest.Memory, index: Int) -> Result[Served, Error] {
  if index == 0 { return receive(device, queues, ram) }
  if index != 1 or queues.len() != QUEUES { return Ok(Served(device:, queues:, interrupts: [])) }
  if device.tx_stopped or device.pending_chain != null { return Ok(Served(device:, queues:, interrupts: [])) }
  var current = device
  var queue = queues[index]
  if !queue.ready { return Ok(Served(device:, queues:, interrupts: [])) }
  for _ in range(queue.size) {
    let taken = match ring.take(queue, ram) {
      Ok(value) => value
      Err(_) => { current = {...current, tx_stopped: true}; break }
    }
    queue = taken.queue
    if let chain = taken.chain {
      var length = 0
      var valid = chain.terminated
      for buffer in chain.buffers {
        if buffer.writable or buffer.length > 65562 - length { valid = false; break }
        let probe = if buffer.length == 0 { 1 } else { buffer.length }
        if guest.locate(ram.ranges, buffer.address, probe) is Err(_) { valid = false; break }
        length += buffer.length
      }
      if valid and length >= 12 {
        match ring.read(chain, ram, 0, length) {
          Ok(frame) => {
            match unix.write_fd(device.tap, frame) {
              Ok(written) => { if written != frame.len() { return Err(errors.VmmError.Host("short TAP write")) } }
              Err(problem) => {
                if problem.errno == 5 or problem.errno == 22 { queue = ring.finish(queue, ram, chain, 0)?; continue }
                if problem.errno != 11 and problem.errno != 35 { return Err(problem) }
                current = {...current, pending_tx: frame, pending_chain: chain}
                break
              }
            }
          }
          Err(_) => ()
        }
      }
      queue = ring.finish(queue, ram, chain, 0)?
    } else { break }
  }
  let settled = ring.settle(queue, ram)?
  let updated = [if i == index { settled.queue } else { queues[i] } for i in range(queues.len())]
  Ok(Served(device: current, queues: updated, interrupts: if settled.interrupt { [index] } else { [] }))
}

## The host descriptors that can give the device work now.
export pure interests(device: Nic, _queues: List[ring.Queue]) -> List[device.Interest] {
  if device.accepted == null { return [] }
  var events: List[Str] = []
  if device.pending_chain != null { events += ["writable"] }
  if device.received.is_empty() and !device.rx_stopped { events += ["readable"] }
  if events.is_empty() { [] } else { [device.Interest(fd: device.tap, events:)] }
}

## Serves a host descriptor of interests that became ready.
export proc ready(device: Nic, queues: List[ring.Queue], ram: guest.Memory, fd: Int, events: List[Str]) -> Result[Served, Error] {
  if fd != device.tap { return Ok(Served(device:, queues:, interrupts: [])) }
  if "error" in events or "hangup" in events or "invalid" in events { return Err(errors.VmmError.Host("TAP descriptor failure")) }
  if queues.len() != QUEUES { return Ok(Served(device:, queues:, interrupts: [])) }
  var result = Served(device:, queues:, interrupts: [])
  if "writable" in events {
    if let chain = device.pending_chain {
      var completed = true
      match unix.write_fd(fd, device.pending_tx) {
        Ok(written) => { if written != device.pending_tx.len() { return Err(errors.VmmError.Host("short TAP write")) } }
        Err(problem) => {
          if problem.errno != 11 and problem.errno != 35 and problem.errno != 5 and problem.errno != 22 { return Err(problem) }
          if problem.errno == 11 or problem.errno == 35 { completed = false }
        }
      }
      if completed {
        let queue = ring.finish(queues[1], ram, chain, 0)?
        let settled = ring.settle(queue, ram)?
        let updated = [queues[0], settled.queue]
        let next = notify({...device, pending_tx: b"", pending_chain: null}, updated, ram, 1)?
        result = {...next, interrupts: if settled.interrupt and 1 not in next.interrupts { [1] + next.interrupts } else { next.interrupts }}
      }
    }
  }
  if "readable" in events and result.device.received.is_empty() and !result.device.rx_stopped {
    match unix.read_fd(fd, 65562) {
      Ok(frame) => {
        if frame.len() >= 12 {
          let received = receive({...result.device, received: frame}, result.queues, ram)?
          return Ok({...received, interrupts: result.interrupts + received.interrupts})
        }
      }
      Err(problem) => { if problem.errno != 11 and problem.errno != 35 { return Err(problem) } }
    }
  }
  Ok(result)
}

## Ends every transfer and returns the device as opened.
export proc reset(device: Nic) -> Result[Nic, Error] { Ok({...device, received: b"", accepted: null, pending_tx: b"", pending_chain: null, tx_stopped: false, rx_stopped: false, rx_chains: []}) }

## Releases every host resource.
export proc close(device: Nic) -> Result[Unit, Error] {
  unix.close_fd(device.tap)
}
