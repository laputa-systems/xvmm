##! The x86 board: RAM, processors, and what each port and address reaches.

use boot.x86.load
use boot.x86.processor
use contracts.device
use contracts.errors
use contracts.layout
use contracts.machine
use devices.irq.keyboard
use devices.serial.uart
use host.kvm
use lifecycle.devices
use memory.guest
use virtio.mmio.transport
use virtio.queue.ring

const RAM_DIRECTORY = p"/dev/shm"

## A virtio device in its register window.
export type Slot = {id: Str, model: devices.Model, transport: transport.Transport, line: Int}

## A machine with its processors, stopped or running.
export type Board = {
  machine: machine.Machine,
  vm: kvm.Vm,
  ram: guest.Memory,
  uart: uart.Uart,
  keyboard: keyboard.Keyboard,
  slots: List[Slot],
}

## The board after one event. output is for the console.
export type Turn = {board: Board, output: Bytes = b"", action: device.Action}

pure slot(index: Int, opened: devices.Opened) -> Slot {
  let model = opened.model
  Slot(
    id: opened.id, model:, line: layout.FIRST_DEVICE_LINE + index,
    transport: transport.fresh(devices.type_number(model), devices.features(model), devices.queue_count(model)),
  )
}

## The complete kernel command line of a machine.
export pure command_line(description: machine.Machine, slots: List[Slot]) -> Result[Str, Error] {
  let given = if let source = description.boot { source.arguments } else { "" }
  let bus = if description.pci { [] } else { ["pci=off"] }
  let root = [root_argument(drive) for drive in description.drives |> where .root |> collect]
  let windows = [f"virtio_mmio.device=4K@0x{(bytes.pack_be(address(index), 4)?).hex()}:{slots[index].line}" for index in range(slots.len())]
  let words = [given, @bus, @root, @(if description.pci { [] } else { windows })]
  Ok((words |> where { . != "" } |> collect).join(" "))
}

pure root_argument(drive: machine.Drive) -> Str {
  let device = if let id = drive.partuuid { f"PARTUUID={id}" } else { "/dev/vda" }
  f"root={device} {if drive.read_only { "ro" } else { "rw" }}"
}

pure address(index: Int) -> Int { layout.MMIO_DEVICES + index * layout.MMIO_DEVICE_SIZE }

## Creates the machine up to its first instruction.
export proc build(description: machine.Machine) -> Result[Board, Error] {
  guard let source = description.boot else { return Err(errors.VmmError.State("the boot source is missing")) }
  return Err(errors.VmmError.Unsupported("the PCI transport")) if description.pci
  let ram = guest.allocate(RAM_DIRECTORY, description.memory)?
  let opened = devices.open_all(description)?
  let slots = [slot(index, opened[index]) for index in range(opened.len())]
  let start = load.load(ram, source, command_line(description, slots)?)?
  var vm = kvm.create()?
  for index in range(ram.ranges.len()) {
    let range = ram.ranges[index]
    kvm.map_memory(vm, index, range.start, ram.map, range.offset, range.length, log_dirty: description.track_dirty_pages)
  }
  for _ in range(description.vcpus) { vm = kvm.add_vcpu(vm)? }
  processor.configure(vm, start.entry, start.instruction)
  Ok(Board(machine: description, vm:, ram:, uart: uart.Uart(), keyboard: keyboard.Keyboard(), slots:))
}

pure same(board: Board) -> Turn { {board, output: b"", action: device.Continue} }

proc uart_step(board: Board, step: uart.Step) -> Result[Turn] {
  if let level = step.line_level { kvm.set_line(board.vm, layout.SERIAL_LINE, level) }
  Ok({board: {...board, uart: step.state}, output: step.output, action: step.action})
}

## Gives the serial port bytes from the console.
export proc type_in(board: Board, data: Bytes) -> Result[Turn, Error] { uart_step(board, uart.received(board.uart, data)) }

proc read_port(board: Board, vcpu: kvm.Vcpu, access: kvm.PortAccess) -> Result[Turn] {
  var current = board
  var values: List[Bytes] = []
  for _ in range(access.count) {
    let port = access.port
    if port >= layout.SERIAL_PORT and port < layout.SERIAL_PORT + 8 and access.width == 1 {
      let step = uart.read(current.uart, port - layout.SERIAL_PORT)
      current = uart_step(current, step)?.board
      values += [step.value]
    } else if port in [layout.KEYBOARD_PORT, layout.KEYBOARD_PORT + 4] and access.width == 1 {
      values += [keyboard.read(current.keyboard, port - layout.KEYBOARD_PORT)?.value]
    } else {
      values += [bytes.zero(access.width)?]
    }
  }
  kvm.reply_port(vcpu, access, bytes.concat(values))
  Ok(same(current))
}

proc write_port(board: Board, access: kvm.PortAccess) -> Result[Turn] {
  return Ok(same(board)) unless access.width == 1
  var turn = same(board)
  var output: List[Bytes] = []
  for value in access.data {
    if access.port >= layout.SERIAL_PORT and access.port < layout.SERIAL_PORT + 8 {
      turn = uart_step(turn.board, uart.write(turn.board.uart, access.port - layout.SERIAL_PORT, value))?
      output += [turn.output]
    } else if access.port in [layout.KEYBOARD_PORT, layout.KEYBOARD_PORT + 4] {
      let step = keyboard.write(turn.board.keyboard, access.port - layout.KEYBOARD_PORT, value)
      turn = {board: {...turn.board, keyboard: step.state}, output: b"", action: step.action}
    }
  }
  Ok({...turn, output: bytes.concat(output)})
}

pure with_slot(board: Board, index: Int, changed: Slot) -> Board {
  {...board, slots: [if at == index { changed } else { board.slots[at] } for at in range(board.slots.len())]}
}

pure slot_index(board: Board, target: Int) -> Int? {
  let index = (target - layout.MMIO_DEVICES) / layout.MMIO_DEVICE_SIZE
  if target >= layout.MMIO_DEVICES and index < board.slots.len() { index } else { null }
}

proc served(board: Board, index: Int, done: devices.Served) -> Result[Board] {
  let before = board.slots[index]
  let configured = {...before.transport, queues: done.queues}
  if done.interrupt { kvm.pulse_line(board.vm, before.line) }
  Ok(with_slot(board, index, {...before, model: done.model, transport: if done.interrupt { transport.interrupted(configured) } else { configured }}))
}

proc read_memory(board: Board, vcpu: kvm.Vcpu, access: kvm.MemoryAccess) -> Result[Turn] {
  let value = if let index = slot_index(board, access.address) {
    let slot = board.slots[index]
    transport.read(slot.transport, devices.configuration(slot.model), access.address % layout.MMIO_DEVICE_SIZE, access.width)?
  } else {
    bytes.zero(access.width)?
  }
  kvm.reply_memory(vcpu, value)
  Ok(same(board))
}

proc activate(board: Board, slot: Slot) -> Result[Slot] {
  for queue in slot.transport.queues {
    if queue.ready {
      if let Err(_) = ring.validate(queue, board.ram.ranges) { return Ok({...slot, transport: transport.failed(slot.transport)}) }
    }
  }
  Ok(slot)
}

proc write_memory(board: Board, access: kvm.MemoryAccess) -> Result[Turn] {
  guard let index = slot_index(board, access.address) else { return Ok(same(board)) }
  let slot = board.slots[index]
  let written = transport.write(slot.transport, access.address % layout.MMIO_DEVICE_SIZE, access.data)?
  let changed = {...slot, transport: written.transport}
  match written.event {
    transport.Nothing => Ok(same(with_slot(board, index, changed)))
    transport.Activate => Ok(same(with_slot(board, index, activate(board, changed)?)))
    transport.Reset => Ok(same(with_slot(board, index, {...changed, model: devices.reset(slot.model)?})))
    transport.Notify(queue) => Ok(same(served(with_slot(board, index, changed), index, devices.notify(slot.model, written.transport.queues, board.ram, queue)?)?))
  }
}

## Serves a device descriptor that became ready.
export proc device_ready(board: Board, index: Int, fd: Int, events: List[Str]) -> Result[Turn, Error] {
  let slot = board.slots[index]
  Ok(same(served(board, index, devices.ready(slot.model, slot.transport.queues, board.ram, fd, events)?)?))
}

## Handles the exit of a stopped processor, if it has one.
export proc handle(board: Board, vcpu: kvm.Vcpu) -> Result[Turn, Error] {
  match kvm.take_exit(vcpu)? {
    kvm.PortRead(access) => read_port(board, vcpu, access)
    kvm.PortWrite(access) => write_port(board, access)
    kvm.MemoryRead(access) => read_memory(board, vcpu, access)
    kvm.MemoryWrite(access) => write_memory(board, access)
    kvm.Halted => Ok({board, output: b"", action: device.Shutdown})
    kvm.Shutdown => Ok({board, output: b"", action: device.Shutdown})
    kvm.Failed(reason) => Err(errors.VmmError.Host(f"vCPU {vcpu.id}: {reason}"))
    kvm.Running => Ok(same(board))
  }
}

## Releases everything build created.
export proc destroy(board: Board) -> Result[Unit, Error] {
  kvm.destroy(board.vm)
  for slot in board.slots { devices.close(slot.model) }
  board.ram.map.close()
}
