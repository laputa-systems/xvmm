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
use lifecycle.bus
use lifecycle.devices
use lifecycle.log
use memory.guest
use virtio.pci.space
use virtio.queue.ring

const RAM_DIRECTORY = p"/dev/shm"

## A virtio device. Its index is its number on the bus.
export type Slot = {id: Str, model: devices.Model}

## A machine with its processors, stopped or running.
export type Board = {
  machine: machine.Machine,
  vm: kvm.Vm,
  ram: guest.Memory,
  uart: uart.Uart,
  keyboard: keyboard.Keyboard,
  slots: List[Slot],
  bus: bus.Bus,
  pending: List[space.NotifiedQueue] = [],
}

## The board after one event. output is for the console.
export type Turn = {board: Board, output: Bytes = b"", action: device.Action, activation_error: Error? = null}

## The complete kernel command line of a machine.
export pure command_line(description: machine.Machine, device_count: Int) -> Result[Str, Error] {
  let given = if let source = description.boot { source.arguments } else { "" }
  let pci = if description.pci { [] } else { ["pci=off"] }
  let root = [root_argument(drive) for drive in description.drives |> where .root |> collect]
  let windows = [f"virtio_mmio.device=4K@0x{(bytes.pack_be(bus.window(index), 4)?).hex()}:{layout.FIRST_DEVICE_LINE + index}" for index in range(device_count)]
  let words = [given, @pci, @root, @(if description.pci { [] } else { windows })]
  Ok((words |> where { . != "" } |> collect).join(" "))
}

pure root_argument(drive: machine.Drive) -> Str {
  let device = if let id = drive.partuuid { f"PARTUUID={id}" } else { "/dev/vda" }
  f"root={device} {if drive.read_only { "ro" } else { "rw" }}"
}

## Creates the machine up to its first instruction. Steps that can fail before
## guest RAM is registered (opening devices, creating the VM, building the bus,
## loading the image, adding processors and configuring them) run first; on
## their failure every opened device, the RAM mapping and the VM are released
## before the error returns. Registering guest memory is the last step; its
## slots belong to the VM, so destroying the VM releases the pin that keeps the
## RAM mapping from closing. A failure whose release steps also fail is
## errors.BuildFailure.Unreleased with every release error kept.
export proc build(description: machine.Machine) -> Result[Board, Error] {
  let ram = guest.allocate(RAM_DIRECTORY, description.memory)?
  let opening = devices.open_all(description)
  let slots = [Slot(id: item.id, model: item.model) for item in opening.opened]
  var vm: kvm.Vm? = null
  let attempt = try {
    if let problem = opening.failure { Err(problem)? }
    var created = kvm.create()?
    vm = created
    let connected = bus.fresh([slot.model for slot in slots], description.pci)?
    let start = load.load(ram, description, command_line(description, slots.len())?)?
    for _ in range(description.vcpus) {
      created = kvm.add_vcpu(created)?
      vm = created
    }
    processor.configure(created, start.entry, start.instruction)?
    for index in range(ram.ranges.len()) {
      let range = ram.ranges[index]
      # KVM_SET_USER_MEMORY_REGION registers the slot or fails without changing it.
      kvm.map_memory(created, index, range.start, ram.map, range.offset, range.length, log_dirty: description.track_dirty_pages)?
    }
    Board(machine: description, vm: created, ram:, uart: uart.Uart(), keyboard: keyboard.Keyboard(), slots:, bus: connected)
  }
  if let Err(problem) = attempt {
    var cleanup: List[Error] = []
    if let created = vm {
      if let Err(failure) = kvm.destroy(created) { cleanup += [failure] }
    }
    for slot in slots {
      if let Err(failure) = devices.close(slot.model) { cleanup += [failure] }
    }
    # The VM destruction above released the slots that pinned the RAM mapping.
    if let Err(failure) = guest.release(ram) { cleanup += [failure] }
    let message = errors.combined(problem, cleanup)
    if !cleanup.is_empty() { return Err(errors.BuildFailure.Unreleased(message, source: problem, cleanup:), cause: problem) }
    return Err(problem)
  }
  attempt
}

pure same(board: Board) -> Turn { Turn(board:, action: device.Continue) }

proc uart_step(board: Board, step: uart.Step) -> Result[Turn] {
  if let level = step.line_level { kvm.set_line(board.vm, layout.SERIAL_LINE, level) }
  Ok(Turn(board: {...board, uart: step.state}, output: step.output, action: step.action))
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
    } else if port == layout.SLEEP_STATUS_PORT and access.width == 1 {
      # ACPI_X_WAKE_STATUS: the wake status bit (ACPI 6.5 section 4.8.3.7).
      values += [bytes.from_ints([128])?]
    } else {
      let done = bus.read_port(current.bus, [slot.model for slot in current.slots], port, access.width)?
      current = {...current, bus: done.bus}
      values += [done.value]
    }
  }
  kvm.reply_port(vcpu, access, bytes.concat(values))
  Ok(same(current))
}

proc write_port(board: Board, access: kvm.PortAccess) -> Result[Turn] {
  if let done = bus.write_port(board.bus, board.vm, access.port, access.data)? { return after_write(board, done) }
  # The ACPI sleep control register: SLP_EN (bit 5) with the S5 sleep type
  # (bits 2 to 4) powers the machine off (ACPI 6.5 section 4.8.3.7).
  if access.port == layout.SLEEP_CONTROL_PORT and access.width == 1 and access.count == 1 {
    let value = bytes.unpack_le(access.data, 1)?
    if value / 32 % 2 == 1 and value / 4 % 8 == 0 { return Ok(Turn(board:, action: device.PowerOff)) }
    return Ok(same(board))
  }
  return Ok(same(board)) unless access.width == 1
  var turn = same(board)
  var output: List[Bytes] = []
  for value in access.data {
    if access.port >= layout.SERIAL_PORT and access.port < layout.SERIAL_PORT + 8 {
      turn = uart_step(turn.board, uart.write(turn.board.uart, access.port - layout.SERIAL_PORT, value))?
      output += [turn.output]
    } else if access.port in [layout.KEYBOARD_PORT, layout.KEYBOARD_PORT + 4] {
      let step = keyboard.write(turn.board.keyboard, access.port - layout.KEYBOARD_PORT, value)
      turn = Turn(board: {...turn.board, keyboard: step.state}, action: step.action)
    }
  }
  Ok({...turn, output: bytes.concat(output)})
}

pure with_model(board: Board, index: Int, model: devices.Model) -> Board {
  {...board, slots: [if at == index { {...board.slots[at], model} } else { board.slots[at] } for at in range(board.slots.len())]}
}

## A full batch can end before take observes an empty queue and rearms EVENT_IDX.
## Keep one retry per queue, in arrival order across devices.
export pure schedule(pending: List[space.NotifiedQueue], index: Int, before: List[ring.Queue], after: List[ring.Queue]) -> Result[List[space.NotifiedQueue], Error] {
  if before.len() != after.len() { return Err(errors.VmmError.State("device changed its queue count")) }
  var next = [item for item in pending if item.device != index or after[item.queue].ready]
  for number in range(after.len()) {
    let queue = after[number]
    let consumed = (queue.next_available - before[number].next_available + 65536) % 65536
    let item = space.NotifiedQueue(device: index, queue: number)
    if consumed > before[number].size { return Err(errors.VmmError.State("device exceeded its queue service limit")) }
    if queue.ready and consumed > 0 and consumed == before[number].size and item not in next { next += [item] }
  }
  Ok(next)
}

proc served(board: Board, index: Int, done: devices.Served) -> Result[Board] {
  let pending = schedule(board.pending, index, bus.queues(board.bus, index), done.queues)?
  let connected = bus.interrupt(bus.with_queues(board.bus, index, done.queues), board.vm, index, done.interrupts)?
  Ok({...with_model(board, index, done.model), bus: connected, pending})
}

proc read_memory(board: Board, vcpu: kvm.Vcpu, access: kvm.MemoryAccess) -> Result[Turn] {
  let done = bus.read(board.bus, [slot.model for slot in board.slots], access.address, access.width)?
  kvm.reply_memory(vcpu, done.value)
  Ok(same({...board, bus: done.bus}))
}

proc notify(board: Board, item: space.NotifiedQueue, scheduled = false) -> Result[Board] {
  let index = item.device
  served(board, index, devices.notify(board.slots[index].model, bus.queues(board.bus, index), board.ram, item.queue, scheduled:)?)
}

## Apply a transport event, keeping host setup errors for the monitor log.
export proc after_write(board: Board, done: bus.Written) -> Result[Turn, Error] {
  let changed = {...board, bus: done.bus}
  match done.event {
    bus.Nothing => Ok(same(changed))
    bus.Activate(index) => {
      for queue in bus.queues(changed.bus, index) {
        if queue.ready { if let Err(_) = ring.validate(queue, board.ram.ranges) { return Ok(same({...changed, bus: bus.failed(changed.bus, index)})) } }
      }
      match devices.activate(changed.slots[index].model, bus.accepted(changed.bus, index)) {
        Ok(active) => {
          var pending = changed.pending
          if changed.bus is bus.Pci(_) {
            let queues = bus.queues(changed.bus, index)
            for number in range(queues.len()) {
              let item = space.NotifiedQueue(device: index, queue: number)
              if queues[number].ready and item not in pending { pending += [item] }
            }
          }
          Ok(same({...with_model(changed, index, active), pending}))
        }
        Err(problem) => Ok(Turn(board: {...changed, bus: bus.failed(changed.bus, index)}, action: device.Continue, activation_error: problem))
      }
    }
    bus.Reset(index) => {
      let reset = with_model(changed, index, devices.reset(board.slots[index].model)?)
      Ok(same({...reset, pending: [item for item in reset.pending if item.device != index]}))
    }
    bus.Notify(notified) => Ok(same(notify(changed, notified)?))
  }
}

## Consume a single retry before returning to the other event sources. A retry
## is the board's own service, not a guest notification.
export proc serve_pending(board: Board) -> Result[Board, Error] {
  if board.pending.is_empty() { return Ok(board) }
  let item = board.pending[0]
  let next = {...board, pending: board.pending[1..]}
  if !bus.active(board.bus, item.device) { return Ok(next) }
  notify(next, item, scheduled: true)
}

proc write_memory(board: Board, access: kvm.MemoryAccess) -> Result[Turn] {
  after_write(board, bus.write(board.bus, board.vm, access.address, access.data)?)
}

## Serves a device descriptor that became ready.
export proc device_ready(board: Board, index: Int, fd: Int, events: List[Str]) -> Result[Turn, Error] {
  Ok(same(served(board, index, devices.ready(board.slots[index].model, bus.queues(board.bus, index), board.ram, fd, events)?)?))
}

## After notification succeeds the caller owns the new board and must retire the previous drive.
export type Replacement = {board: Board, previous: devices.Model}

## On failure the original board and backing file are still usable.
export proc replace_drive(board: Board, id: Str, path: Path, journal: log.Log) -> Result[Replacement, Error] {
  for index in range(board.slots.len()) {
    if board.slots[index].id == id {
      let previous = board.slots[index].model
      let opened = devices.open_replacement(previous, path)?
      let connected = match bus.reconfigure(board.bus, board.vm, index) {
        Ok(value) => value
        Err(problem) => {
          if let Err(cleanup) = devices.close(opened) {
            log.cleanup(journal, "closing rejected backing", cleanup, "lifecycle/board.xsh")
          }
          return Err(problem)
        }
      }
      let drives = [if drive.id == id { {...drive, path} } else { drive } for drive in board.machine.drives]
      let changed = {...with_model(board, index, opened), bus: connected, machine: {...board.machine, drives}}
      return Ok(Replacement(board: changed, previous:))
    }
  }
  Err(errors.VmmError.Invalid(f"no drive {id}"))
}

## Handles the exit of a stopped processor, if it has one.
export proc handle(board: Board, vcpu: kvm.Vcpu) -> Result[Turn, Error] {
  match kvm.take_exit(vcpu)? {
    kvm.PortRead(access) => read_port(board, vcpu, access)
    kvm.PortWrite(access) => write_port(board, access)
    kvm.MemoryRead(access) => read_memory(board, vcpu, access)
    kvm.MemoryWrite(access) => write_memory(board, access)
    kvm.Halted => Ok(Turn(board:, action: device.Shutdown))
    kvm.Shutdown => Ok(Turn(board:, action: device.Shutdown))
    kvm.Failed(reason) => Err(errors.VmmError.Host(f"vCPU {vcpu.id}: {reason}"))
    kvm.Running => Ok(same(board))
  }
}

## Releases everything build created: every processor, every opened device and
## the RAM mapping, even when one release fails. No failure is dropped; the
## first is the cause and the message names every failed release.
export proc destroy(board: Board) -> Result[Unit, Error] {
  var cleanup: List[Error] = []
  if let Err(problem) = kvm.destroy(board.vm) { cleanup += [problem] }
  for slot in board.slots {
    if let Err(problem) = devices.close(slot.model) { cleanup += [problem] }
  }
  if let Err(problem) = guest.release(board.ram) { cleanup += [problem] }
  if cleanup.is_empty() { return Ok(()) }
  if cleanup.len() == 1 { return Err(cleanup[0]) }
  Err(errors.VmmError.Host(errors.combined(cleanup[0], cleanup[1..])), cause: cleanup[0])
}
