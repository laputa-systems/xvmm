use contracts.machine
use devices.net.nic
use lifecycle.bus
use lifecycle.devices
use virtio.mmio.transport
use virtio.pci.space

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
if let devices.Net(active) = devices.activate(model, bus.accepted(windows, 1)) {
  assert active.accepted == 128
  assert nic.reset(active)?.accepted == 0
} else { exit 1 }
print "transport negotiation controls passed"
