use contracts.machine
use devices.net.nic
use devices.vsock.vsock
use driver
use memory.guest
use virtio.queue.ring

let ram = driver.memory()?
defer ram.map.close()?
let blank = ring.Queue()
let queue = driver.queue(size: 2, start: 65534)
let packet = vsock.Packet(host_port: 9, guest_port: 7, kind: vsock.Reset)
let settings = machine.Vsock(guest_cid: 10, path: p"unused")
var socket = vsock.Vsock(settings:, listener: -1, pending: [packet for _ in range(64)])
var rx = queue
driver.descriptor(ram, 0, driver.DATA, 44, flags: driver.DEVICE_WRITES)
driver.descriptor(ram, 1, driver.DATA + 44, 44, flags: driver.DEVICE_WRITES)
for batch in range(32) {
  driver.offer(ram, rx.next_available, [0, 1], size: 2)
  let done = vsock.notify(socket, [rx, blank, blank], ram, 0)?
  assert done.queues[0].next_available == batch * 2
  assert done.queues[0].next_used == batch * 2
  assert done.device.pending.len() == 62 - batch * 2
  socket = done.device
  rx = done.queues[0]
}
print "vsock saturation and wrap passed"
let interface = machine.NetworkInterface(id: "eth0", tap: "tap%d", mac: null)
assert nic.open(interface) is Err(_)
let frame = driver.pattern(1, 128)?
let model = nic.Nic(interface:, tap: -1, accepted: 32768, received: frame)
driver.offer(ram, 0, [0, 1], size: 2)
let dropped = nic.notify(model, [driver.queue(size: 2), blank], ram, 0)?
assert dropped.device.received.is_empty() and dropped.device.rx_chains.is_empty()
assert driver.used(ram, 0, 2, size: 2)? == "2 [0:0 1:0]"
driver.chain(ram, 0, [
  driver.Piece(address: driver.DATA, length: 44, writable: true),
  driver.Piece(address: driver.DATA + 44, length: 44, writable: true),
])
driver.offer(ram, 2, [0], size: 2)
let exhausted = nic.notify(model, dropped.queues, ram, 0)?
assert exhausted.device.received.is_empty() and exhausted.device.rx_chains.is_empty()
assert driver.used(ram, 2, 1, size: 2)? == "3 [0:0]"
driver.descriptor(ram, 0, driver.DATA, 64, flags: driver.DEVICE_WRITES)
driver.descriptor(ram, 1, driver.DATA + 64, 64, flags: driver.DEVICE_WRITES)
driver.offer(ram, 3, [0, 1], size: 2)
let merged = nic.notify(model, exhausted.queues, ram, 0)?
assert driver.used(ram, 3, 2, size: 2)? == "5 [0:64 1:64]"
assert guest.read(ram, driver.DATA, 128)? == bytes.concat([frame[..10], b"\x02\x00", frame[12..]])
print "network merged RX saturation and recovery passed"
let path = fp"{env.get("HOME")?}/.s/service-{random.secure_bytes(8)?.hex()}"
path.parent().mkdir(parents: true)
let listener = unix.listen_stream(path)?
defer path.remove()?
defer unix.close_fd(listener)?
let peer = unix.connect_stream(path, 1s)?
defer unix.close_fd(peer)?
let tap = unix.accept_stream(listener, 1s)?
defer unix.close_fd(tap)?
let fill = bytes.zero(4096)?
var sent = 0
for _ in range(2048) {
  match unix.write_fd(tap, fill) {
    Ok(n) => { sent += n }
    Err(error) => { assert error.errno == 11; break }
  }
}
assert sent > 0
driver.descriptor(ram, 0, driver.DATA, 128)
driver.offer(ram, 0, [0])
let pending = nic.notify(nic.Nic(interface:, tap:, accepted: 0), [blank, driver.queue()], ram, 1)?
assert pending.device.pending_chain != null and pending.queues[1].next_used == 0
for terminal in ["error", "hangup", "invalid"] {
  let idle = nic.Nic(interface:, tap:, accepted: 0)
  assert nic.ready(idle, [blank, blank], ram, tap, [terminal]) is Err(_)
  assert nic.ready(pending.device, pending.queues, ram, tap, [terminal]) is Err(_)
}
while sent > 0 {
  let drained = unix.read_fd(peer, 65536)?
  assert !drained.is_empty()
  sent -= drained.len()
}
assert unix.write_fd(peer, frame)? == 128
let resumed = nic.ready(pending.device, pending.queues, ram, tap, ["writable", "readable"])?
assert resumed.device.received == frame and resumed.device.pending_chain == null
assert resumed.queues[1].next_used == 1
assert unix.read_fd(peer, 128)? == guest.read(ram, driver.DATA, 128)?
print "network stalled TX and simultaneous RX passed"
