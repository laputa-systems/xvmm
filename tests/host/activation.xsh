use contracts.machine
use devices.net.nic
use lifecycle.bus
use lifecycle.board
use lifecycle.devices
use virtio.mmio.transport
use virtio.pci.space
use virtio.queue.ring

let network = machine.NetworkInterface(id: "eth0", tap: "tap0", mac: null)
let model = devices.Net(nic.Nic(interface: network, tap: -1))
let window = transport.fresh(nic.TYPE, 65535, nic.QUEUES)
let kind = space.Kind(device_type: nic.TYPE, features: 65535, queue_count: nic.QUEUES)
let pci = space.Function(kind:, queues: window.queues, accepted: 32)
let windows = bus.Windows([window, {...window, accepted: 128}])
let functions = bus.Pci(space.Space(functions: [pci]))
assert bus.accepted(windows, 0) == 0
assert bus.accepted(windows, 1) == 128
assert bus.accepted(functions, 0) == 32
assert !bus.active(windows, 0)
let started = bus.Windows([{...window, status: 15}])
assert bus.active(started, 0)
assert !bus.active(bus.failed(started, 0), 0)
assert !bus.active(bus.Windows([{...window, status: 143}]), 0)
assert devices.activate(model, bus.accepted(windows, 1)) is Err(_)
let active = nic.Nic(interface: network, tap: -1, accepted: bus.accepted(windows, 1))
assert active.accepted == 128
assert nic.reset(active)?.accepted == null
assert nic.reset({...active, accepted: 0})?.accepted == null
let queue = ring.Queue(size: 8, ready: true, next_available: 65532)
let full = {...queue, next_available: 4}
let one = space.NotifiedQueue(device: 0, queue: 0)
let two = space.NotifiedQueue(device: 1, queue: 0)
assert board.schedule([], 0, [queue], [full]) == [one]
assert board.schedule([two, one], 0, [queue], [full]) == [two, one]
assert board.schedule([two], 0, [queue], [full]) == [two, one]
assert board.schedule([two], 0, [full], [full]) == [two]
assert board.schedule([one, two], 0, [queue], [{...full, ready: false}]) == [two]
assert board.schedule([], 0, [queue], [{...full, next_available: 3}]).is_empty()
print "transport negotiation controls passed"
