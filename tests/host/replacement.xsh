use api.routes
use contracts.machine
use devices.block.block
use devices.irq.keyboard
use devices.serial.uart
use host.kvm
use lifecycle.board
use lifecycle.bus
use lifecycle.devices
use lifecycle.events
use lifecycle.log
use memory.guest
use virtio.mmio.transport

proc descriptors() -> Result[Int] { Ok((fs.children(p"/proc/self/fd")? |> collect).len()) }

tempdir dir {
  let before = dir / "before"
  let after = dir / "after"
  before.write(bytes.zero(512)?)
  after.write(bytes.zero(1024)?)
  let drive = machine.Drive(id: "d", path: before, root: false)
  let old = block.open(drive)?
  let vm = kvm.create()?
  defer kvm.destroy(vm)?
  let ram = guest.allocate(dir, 4096)?
  defer ram.map.close()?
  let slot = board.Slot(id: "d", model: devices.Block(old))
  let config = machine.Machine(drives: [drive])
  let windows = bus.Windows([transport.fresh(block.TYPE, 0, 1)])
  let current = board.Board(machine: config, vm:, ram:, uart: uart.Uart(), keyboard: keyboard.Keyboard(), slots: [slot], bus: windows)
  let count = descriptors()?
  let broken = {...current, vm: {...vm, fd: -1}}
  let journal = log.Log(id: "test", level: log.Off)
  for _ in range(10) {
    assert board.replace_drive(broken, "d", after, journal) is Err(_)
    assert board.replace_drive(current, "d", dir / "absent", journal) is Err(_)
    assert old.file.read_at(0, 512)? == bytes.zero(512)?
    assert descriptors()? == count
  }
  let control = routes.Control(id: "test", phase: routes.Running, machine: config)
  let monitor = events.Monitor(control:, server: null, board: current, log: journal, console: false)
  let changed = events.perform(monitor, routes.ReplaceDrive(routes.DriveChange(id: "d", path: after)))?
  assert changed.control.machine.drives[0].path == after
  assert old.file.size() is Err(_)
  assert descriptors()? == count
  guard let result = changed.board else { exit 1 }
  assert result.machine.drives[0].path == after
  if let devices.Block(new) = result.slots[0].model {
    assert new.file.size()? == 1024
    block.close(new)
  } else { exit 1 }
}
print "replacement ownership controls passed"
