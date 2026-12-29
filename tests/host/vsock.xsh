use contracts.machine
use devices.vsock.vsock
use driver
use memory.guest
use virtio.queue.ring

proc send(ram: guest.Memory, socket: vsock.Vsock, op: Int, flags = 0, data = b"", credit = 0) -> Result[vsock.Vsock, Error] {
  let wire = bytes.concat([
    bytes.pack_le(10, 8)?, bytes.pack_le(2, 8)?, bytes.pack_le(7, 4)?, bytes.pack_le(9, 4)?,
    bytes.pack_le(data.len(), 4)?, bytes.pack_le(1, 2)?, bytes.pack_le(op, 2)?,
    bytes.pack_le(flags, 4)?, bytes.pack_le(credit, 4)?, bytes.zero(4)?, data,
  ])
  guest.write(ram, driver.DATA, wire)
  driver.descriptor(ram, 0, driver.DATA, wire.len())
  driver.offer(ram, 0, [0])
  let blank = ring.Queue()
  let done = vsock.notify(socket, [blank, driver.queue(), blank], ram, 1)?
  assert done.queues[1].next_used == 1
  Ok(done.device)
}

let ram = driver.memory()?
defer ram.map.close()?
let path = fp"{env.get("HOME")?}/.s/vsock-{random.secure_bytes(8)?.hex()}"
path.parent().mkdir(parents: true)
let model = vsock.open(machine.Vsock(guest_cid: 10, path:))?
defer vsock.close(model)?
let queues = [ring.Queue(), ring.Queue(), ring.Queue()]
let peer = unix.connect_stream(path, 1s)?
defer unix.close_fd(peer)?
let fd = unix.accept_stream(model.listener, 1s)?
let link_value = vsock.Connection(guest_port: 7, host_port: 9, fd:)
let half = send(ram, {...model, connections: [link_value]}, 4, flags: 2)?
assert half.connections[0].write_shutdown
let closed = send(ram, half, 4, flags: 1)?
assert closed.connections.is_empty() and closed.pending[0].kind == vsock.Reset
print "cumulative shutdown passed"

let client = unix.connect_stream(path, 1s)?
defer unix.close_fd(client)?
let host = unix.accept_stream(model.listener, 1s)?
let window = bytes.zero(65536)?
let active = {...link_value, fd: host}
let full = send(ram, {...model, connections: [active]}, 5, data: window)?
assert full.pending[0].kind == vsock.CreditUpdate and full.pending[0].forwarded == 65536
assert unix.read_fd(client, 65536)? == window
var filled = 0
for _ in range(2048) {
  match unix.write_fd(host, window) {
    Ok(n) => { filled += n }
    Err(problem) => { assert problem.errno == 11; break }
  }
}
assert filled > 0
let stalled = send(ram, full, 5, data: window)?
assert stalled.connections[0].outgoing == window
let asked = send(ram, stalled, 7)?
assert asked.pending[1].forwarded == 65536
while filled > 0 {
  let drained = unix.read_fd(client, 65536)?
  assert !drained.is_empty()
  filled -= drained.len()
}
let resumed = vsock.ready(asked, queues, ram, host, ["writable"])?.device
assert resumed.pending[2].kind == vsock.CreditUpdate and resumed.pending[2].forwarded == 131072
assert unix.read_fd(client, 65536)? == window
print "immediate and stalled credit recovery passed"

let buffered = {...active, incoming: b"first", credit_requested: true}
let granted = send(ram, {...model, connections: [buffered]}, 5, data: b"x", credit: 10)?
assert granted.pending[0].data == b"first"
assert unix.read_fd(client, 1)? == b"x"
let other = vsock.Packet(host_port: 10, guest_port: 7, kind: vsock.Reset)
let reset = send(ram, {...granted, pending: [@granted.pending, other]}, 3)?
assert reset.connections.is_empty() and reset.pending == [other]
assert unix.read_fd(client, 1)?.is_empty()
print "buffered order and reset isolation passed"

let waiting = unix.connect_stream(path, 1s)?
defer unix.close_fd(waiting)?
let stale = [{...link_value, fd: -1, host_port: 9 + i, phase: vsock.Cancelled} for i in range(16)]
let old = vsock.Packet(host_port: 9, guest_port: 7, kind: vsock.Request)
let busy = {...model, connections: stale, pending: [old, other], next_port: 9}
assert vsock.interests(busy, queues)[0].fd == model.listener
let admitted = vsock.ready(busy, queues, ram, model.listener, ["readable"])?.device
assert admitted.connections.len() == 16 and admitted.pending == [other]
let reading = admitted.connections[15]
assert reading.phase == vsock.ReadingRequest and reading.host_port == 9
let incumbent = unix.connect_stream(path, 1s)?
defer unix.close_fd(incumbent)?
let accepted = unix.accept_stream(model.listener, 1s)?
defer unix.close_fd(accepted)?
assert unix.write_fd(waiting, b"CONNECT 7\n")? == 10
let collision = {...model, connections: [reading, {...link_value, fd: accepted}]}
let unique = vsock.ready(collision, queues, ram, reading.fd, ["readable"])?.device
assert unique.connections.len() == 1 and unique.connections[0].fd == accepted and unique.pending.is_empty()
print "listener reclamation and handshake collision passed"

let ended = [{...item, phase: vsock.PeerClosed} for item in stale]
let unread = [vsock.Packet(host_port: item.host_port, guest_port: 7, kind: vsock.Data, data: b"last") for item in ended]
let blocked = {...model, connections: ended, pending: unread}
assert vsock.interests(blocked, queues).is_empty()
let room = {...blocked, pending: unread[1..]}
assert vsock.interests(room, queues)[0].fd == model.listener
let refusing = {...buffered, fd: accepted}
let stopped = send(ram, {...model, connections: [refusing]}, 4, flags: 1, credit: 10)?
assert stopped.pending.is_empty() and stopped.connections[0].incoming.is_empty()
let transient = unix.connect_stream(path, 1s)?
let started = vsock.ready(model, queues, ram, model.listener, ["readable"])?.device
let endpoint = started.connections[0].fd
assert unix.write_fd(transient, b"CONNECT 7\nx")? == 11
unix.close_fd(transient)
let request = vsock.ready(started, queues, ram, endpoint, ["readable"])?.device
assert request.connections[0].phase == vsock.AwaitingResponse and request.connections[0].incoming == b"x"
let saturated = {...request, pending: [old for _ in range(64)]}
assert endpoint in [item.fd for item in vsock.interests(saturated, queues) if "readable" in item.events]
let cancelled = vsock.ready(saturated, queues, ram, endpoint, ["readable"])?.device
assert cancelled.connections[0].phase == vsock.Cancelled and cancelled.connections[0].fd == -1
assert cancelled.pending.len() == 64
print "pending peer data, receive shutdown and cancelled handshake passed"

# A published reset waits for a guest event-queue notification: the board's own
# service retry must not acknowledge it, while a guest notification does.
let event = driver.queue(size: 1)
driver.descriptor(ram, 0, driver.DATA, 8, flags: driver.DEVICE_WRITES)?
driver.set_flags(ram, 1)?
driver.offer(ram, 0, [0], size: 1)?
let armed = vsock.transport_reset({...model, connections: [], pending: []})
let published = vsock.notify(armed, [queues[0], queues[1], event], ram, 2)?
assert published.device.event_ack and !published.device.reset_event
assert published.interrupts == [2]
assert published.queues[2].next_available == 1 and published.queues[2].next_used == 1
assert bytes.unpack_le(guest.read(ram, driver.DATA, 4)?, 4)? == 0
let retried = vsock.notify(published.device, published.queues, ram, 2, scheduled: true)?
assert retried.device.event_ack
let acknowledged = vsock.notify(retried.device, retried.queues, ram, 2)?
assert !acknowledged.device.event_ack
driver.set_flags(ram, 0)?
print "event retry preserves the reset acknowledgment passed"

# A chain whose total length cannot be a used-ring length is finished with
# zero bytes and the reset stays armed.
let wide = driver.queue(size: 2)
driver.descriptor(ram, 0, driver.DATA, 4, flags: driver.DEVICE_WRITES + driver.NEXT, next: 1)?
driver.descriptor(ram, 1, driver.DATA, 4294967295, flags: driver.DEVICE_WRITES)?
driver.offer(ram, 0, [0], size: 2)?
let unwritable = vsock.notify(vsock.transport_reset({...model, connections: [], pending: []}), [queues[0], queues[1], wide], ram, 2)?
assert unwritable.device.reset_event and !unwritable.device.event_ack
assert unwritable.queues[2].next_used == 1 and unwritable.queues[2].settled == 1
assert driver.used(ram, 0, 1, size: 2)? == "1 [0:0]"
print "unrepresentable event chain is finished with zero length"
