use contracts.layout
use contracts.machine
use devices.irq.keyboard
use devices.net.nic
use devices.serial.uart
use devices.vsock.vsock
use driver
use host.kvm
use lifecycle.board
use lifecycle.bus
use lifecycle.devices
use virtio.pci.space
use virtio.queue.ring

pure select_register(pci: space.Space, offset: Int) -> Result[space.Space, Error] {
  let address = 2147483648 + 2048 + offset
  Ok(space.write_port(pci, 3320, bytes.pack_le(address, 4)?)?.space)
}

let interface = machine.NetworkInterface(id: "net", tap: "unused", mac: b"\x02\x03\x04\x05\x06\x07")
let model = devices.Net(nic.Nic(interface:, tap: -1))
let kind = space.Kind(device_type: nic.TYPE, features: 0, queue_count: 2)
let base = layout.PCI_CONFIG + 32768
let fresh = space.fresh([kind])?
var pci = space.write(fresh, base + 4, bytes.pack_le(2, 2)?)?.space
let configurations = [devices.configuration(model)]
let original = bytes.unpack_le(space.read(fresh, configurations, base + 16, 4)?.value, 4)?.bit_and(4294967280)
let shifted = space.write(fresh, base + 18, b"\x00\xe0")?.space
let enabled = space.write(shifted, base + 4, b"\x02")?.space
let moved = 3758096384
assert space.read(enabled, configurations, moved + 16384, 4)?.value == b"\x02\x03\x04\x05"
assert space.read(enabled, configurations, original + 16384, 4)?.value == bytes.zero(4)?
let disabled = space.write_port(select_register(enabled, 4)?, 3324, b"\x00")?.space
assert space.read(disabled, configurations, moved + 16384, 4)?.value == bytes.zero(4)?
let relocated = space.write_port(select_register(disabled, 16)?, 3326, b"\x00\xd0")?.space
let active = space.write_port(select_register(relocated, 4)?, 3324, b"\x02")?.space
assert space.read(active, configurations, 3489660928 + 16384, 4)?.value == b"\x02\x03\x04\x05"
assert space.read(active, configurations, moved + 16384, 4)?.value == bytes.zero(4)?
let selected = select_register(active, 0)?
assert space.read_port(selected, configurations, 3321, 2)?.value == b"\x08\x00"
assert space.read_port(selected, configurations, 3327, 2)?.value == b"\xff\xff"
let cleared = space.write_port(selected, 3323, b"\x00")?.space
assert space.read_port(cleared, configurations, 3324, 4)?.value == b"\xff\xff\xff\xff"
let restored = space.write_port(cleared, 3323, b"\x80")?.space
assert space.read_port(restored, configurations, 3324, 2)?.value == bytes.pack_le(6900, 2)?
print "partial configuration accesses and BAR transitions passed"
let capability = base + 132
assert space.read(pci, configurations, capability + 3, 1)?.value == b"\x05"
pci = space.write(pci, capability + 8, bytes.pack_le(16385, 4)?)?.space
pci = space.write(pci, capability + 12, bytes.pack_le(4, 4)?)?.space
pci = select_register(pci, 148)?
let port = bus.read_port(bus.Pci(pci), [model], 3324, 4)?
assert port.value == b"\x03\x04\x05\x06"
assert space.read(pci, configurations, capability + 16, 4)?.value == port.value
assert space.read_port(pci, configurations, 3324, 2)?.value == port.value[..2]
assert space.read_port(pci, configurations, 3325, 1)?.value == port.value[1..2]
assert space.read(pci, configurations, capability + 17, 1)?.value == port.value[1..2]
assert space.read(pci, configurations, base + 3, 2)?.value == b"\xff\xff"
let command = space.write(pci, capability + 8, bytes.pack_le(20, 4)?)?.space
let indirect_ack = space.write(command, capability + 17, b"\x01")?.space
assert space.read(indirect_ack, configurations, original + 20, 1)?.value == b"\x01"
let driver_status = space.write_port(indirect_ack, 3326, b"\x03")?.space
assert space.read(driver_status, configurations, original + 20, 1)?.value == b"\x03"
pci = space.write_port(select_register(pci, 140)?, 3324, bytes.pack_le(22, 4)?)?.space
pci = space.write_port(select_register(pci, 144)?, 3324, bytes.pack_le(2, 4)?)?.space
pci = space.write_port(select_register(pci, 148)?, 3324, bytes.pack_le(1, 4)?)?.space
assert space.read(pci, configurations, capability + 16, 4)?.value == bytes.pack_le(1, 4)?
pci = space.write(pci, capability + 12, bytes.pack_le(8, 4)?)?.space
assert space.read(pci, configurations, capability + 16, 4)?.value == bytes.zero(4)?
print "PCI_CFG port and MMIO access passed"

let pair = space.fresh([kind, kind])?
let both = [b"abcd", b"wxyz"]
let four = space.write(pair, capability + 12, bytes.pack_le(4, 4)?)?.space
for offset in [524287, 524288 + 16384] {
  let outside = space.write(four, capability + 8, bytes.pack_le(offset, 4)?)?.space
  assert space.read(outside, both, capability + 16, 4)?.value == bytes.zero(4)?
}
let local = space.write(four, capability + 8, bytes.pack_le(16384, 4)?)?.space
assert space.read(local, both, capability + 16, 4)?.value == b"abcd"
assert space.read(local, both, capability + 16, 2)?.value == b"ab"
let invalid = space.write(local, capability + 12, bytes.pack_le(3, 4)?)?.space
assert space.read(invalid, both, capability + 16, 4)?.value == bytes.zero(4)?
let one = space.write(pair, capability + 12, bytes.pack_le(1, 4)?)?.space
let status = space.write(one, capability + 8, bytes.pack_le(20, 4)?)?.space
let alternate = space.write(status, capability + 4, bytes.pack_le(1, 4)?)?.space
let neighbor = space.write(one, capability + 8, bytes.pack_le(524288 + 20, 4)?)?.space
for rejected in [alternate, neighbor] {
  let result = space.write(rejected, capability + 16, bytes.pack_le(1, 4)?)?
  assert result.space == rejected and result.event is space.Nothing and result.messages.is_empty()
}
let written = space.write(status, capability + 16, bytes.pack_le(1, 4)?)?.space
assert space.read(written, both, capability + 16, 4)?.value == bytes.pack_le(1, 4)?
assert written.functions[1] == pair.functions[1]
assert space.read(written, both, capability + 8, 4)?.value == bytes.pack_le(20, 4)?
print "PCI_CFG device boundaries and selector retention passed"

let ram = driver.memory()?
defer ram.map.close()?
let socket = vsock.Vsock(settings: machine.Vsock(guest_cid: 10, path: p"unused"), listener: -1,
  pending: [vsock.Packet(host_port: 9, guest_port: 7, kind: vsock.Reset)])
let vm = kvm.Vm(kvm: -1, fd: -1, vcpus: [])
let slot = board.Slot(id: "vsock", model: devices.Vsock(socket))
let transport = space.fresh([space.Kind(device_type: vsock.TYPE, features: 0, queue_count: 3)])?
let opened = space.write(transport, base + 4, bytes.pack_le(2, 2)?)?.space
let bar = bytes.unpack_le(space.read(opened, [b""], base + 16, 4)?.value, 4)?.bit_and(4294967280)
let status_address = bar + 20
let vector = space.write(opened, bar + 32768, bytes.pack_le(123, 4)?)?.space
let initial = space.write(vector, status_address, b"\x00")?
assert initial.event is space.Nothing
assert space.read(initial.space, [b""], bar + 32768, 4)?.value == bytes.pack_le(123, 4)?
let acknowledged = space.write(initial.space, status_address, b"\x01")?.space
let identified = space.write(acknowledged, status_address, b"\x03")?.space
let negotiated = space.write(identified, status_address, b"\x0b")?.space
let function = {...negotiated.functions[0], accepted: 1, queues: [driver.queue(), ring.Queue(), ring.Queue()]}
let prepared = {...negotiated, functions: [function]}
let idle = board.Board(machine: machine.Machine(), vm:, ram:, uart: uart.Uart(), keyboard: keyboard.Keyboard(), slots: [slot], bus: bus.Pci(prepared))
driver.descriptor(ram, 0, driver.DATA, 44, flags: driver.DEVICE_WRITES)
driver.offer(ram, 0, [0])
let started = board.after_write(idle, bus.write(idle.bus, vm, status_address, b"\x0f")?)?.board
assert started.pending == [space.NotifiedQueue(device: 0, queue: 0)]
let served = board.serve_pending(started)?
assert served.pending.is_empty() and driver.used(ram, 0, 1)? == "1 [0:44]"
let failed = bus.write(started.bus, vm, status_address, b"\x8f")?.bus
let path = fp"{env.get("HOME")?}/.s/pci-{random.secure_bytes(8)?.hex()}"
path.parent().mkdir(parents: true)
let listener = unix.listen_stream(path)?
defer path.remove()?
defer unix.close_fd(listener)?
for stopped in [failed, bus.failed(started.bus, 0)] {
  assert !bus.active(stopped, 0)
  let reset = bus.write(stopped, vm, status_address, b"\x00")?
  assert reset.event is bus.Reset(_)
  let peer = unix.connect_stream(path, 1s)?
  defer unix.close_fd(peer)?
  let fd = unix.accept_stream(listener, 1s)?
  let attached = {...socket, listener, connections: [vsock.Connection(guest_port: 7, host_port: 9, fd:)]}
  let live = {...started, bus: stopped, slots: [{...slot, model: devices.Vsock(attached)}]}
  let clean = board.after_write(live, reset)?.board
  assert unix.read_fd(peer, 1)?.is_empty()
  assert clean.pending.is_empty() and !bus.queues(clean.bus, 0)[0].ready and bus.accepted(clean.bus, 0) == 0
  assert bus.read(clean.bus, [slot.model], base + 4, 2)?.value == bytes.pack_le(2, 2)?
  assert bus.read(clean.bus, [slot.model], bar + 32768, 4)?.value == bytes.zero(4)?
}
print "PCI preposted queue service and failed function reset passed"
