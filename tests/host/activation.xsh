use api.routes
use api.server
use contracts.machine
use devices.irq.keyboard
use devices.net.nic
use devices.serial.uart
use host.kvm
use lifecycle.bus
use lifecycle.board
use lifecycle.devices
use lifecycle.events
use lifecycle.log
use memory.guest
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
for transport_bus in [windows, functions] {
  let idle = bus.read_port(transport_bus, [model], 3319, 4)?
  assert idle.bus == transport_bus and idle.value == bytes.zero(4)?
}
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
assert board.schedule([], 0, [queue], [full])? == [one]
assert board.schedule([two, one], 0, [queue], [full])? == [two, one]
assert board.schedule([two], 0, [queue], [full])? == [two, one]
assert board.schedule([two], 0, [full], [full])? == [two]
assert board.schedule([one, two], 0, [queue], [{...full, ready: false}])? == [two]
assert board.schedule([], 0, [queue], [{...full, next_available: 3}])?.is_empty()
assert board.schedule([], 0, [queue], [{...full, next_available: 5}]) is Err(_)
assert board.schedule([], 0, [queue], []) is Err(_)
tempdir dir {
  let ram = guest.allocate(dir, 4096)?
  defer ram.map.close()?
  let vm = kvm.Vm(kvm: -1, fd: -1, vcpus: [])
  let config = machine.Machine()
  let slot = board.Slot(id: "eth0", model:)
  let idle = board.Board(machine: config, vm:, ram:, uart: uart.Uart(), keyboard: keyboard.Keyboard(), slots: [slot, slot], bus: windows, pending: [one, two])
  let failed = board.after_write(idle, bus.Written(bus: started, event: bus.Activate(0)))?
  assert failed.activation_error != null and !bus.active(failed.board.bus, 0)
  let reset = board.after_write(idle, bus.Written(bus: windows, event: bus.Reset(0)))?
  assert reset.board.pending == [two]
  let path = fp"{env.get("HOME")?}/.s/turn-{random.secure_bytes(8)?.hex()}"
  path.parent().mkdir(parents: true)
  let api = server.open(path, 1024)?
  defer server.close(api)?
  let client = unix.connect_stream(path, 1s)?
  defer unix.close_fd(client)?
  let control = routes.Control(id: "test", phase: routes.Paused, machine: config)
  let paused = events.Monitor(control:, server: api, board: idle, log: log.Log(id: "test", level: log.Off), console: false)
  let waiting = events.poll_turn(paused)?
  assert waiting.ready[0].fd == api.listener
  if let current = waiting.monitor.board { assert current.pending == [one, two] } else { exit 1 }
  let polled = events.poll_turn({...paused, control: {...control, phase: routes.Running}})?
  assert polled.ready[0].fd == api.listener
  if let current = polled.monitor.board { assert current.pending == [two] } else { exit 1 }
}
print "transport negotiation and event turn controls passed"
