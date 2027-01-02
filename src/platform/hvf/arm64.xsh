##! The AArch64 monitor on Apple Silicon Hypervisor.framework: one machine that
##! boots an arm64 Linux Image or the probe image from the board's device tree,
##! with an ns16550a serial port, a PL031 RTC and virtio-mmio devices (block
##! disks and the socket device) in the MMIO window, a GICv3 and the architected
##! timer, and PSCI over HVC.

use api.arguments
use api.config
use api.http
use api.routes
use api.server
use boot.arm64.board
use boot.arm64.image
use boot.arm64.layout
use contracts.errors
use contracts.machine
use devices.serial.uart
use lifecycle.devices
use host.hvf
use lifecycle.log
use memory.guest
use virtio.mmio.transport
use virtio.queue.ring

const FAILED = 1

const PAGE = 16384
const CHUNK = 4194304
# PSTATE at EL1 with DAIF masked.
const EL1H_MASKED = 965
# SCTLR_EL1 with the MMU and caches off.
const SCTLR_RESET = 818939904
# The MPIDR_EL1 value of the first processor: bit 31 set, affinity in the low bits.
const MPIDR_CORE = 2147483648

# PSCI function identifiers.
const PSCI_VERSION_FN = 2214592512
const PSCI_CPU_OFF = 2214592514
const PSCI_CPU_ON_64 = 2214592515
const PSCI_CPU_ON_32 = 3288334339
const PSCI_AFFINITY_INFO_64 = 2214592516
const PSCI_AFFINITY_INFO_32 = 3288334340
const PSCI_MIGRATE_INFO_TYPE = 2214592518
const PSCI_SYSTEM_OFF = 2214592520
const PSCI_SYSTEM_RESET = 2214592521
const PSCI_FEATURES = 2214592522
const SMCCC_VERSION_FN = 2147483648
const PSCI_VERSION_VALUE = 65537

# Exception classes of ESR_EL2.
const EC_WFI_WFE = 1
const EC_HVC64 = 22
const EC_SYSRG_TRAP = 24
const EC_INSTRUCTION_ABORT = 32
const EC_DATA_ABORT = 36

# The interrupt mask bit of PSTATE.
const IRQ_MASKED = 128

# One virtual CPU of the board: its framework handle, whether it is powered on,
# whether it has a run in flight whose exit is not yet taken, and whether it
# entered the guest since the last virtio line went up.
type Cpu = {vcpu: hvf.Vcpu, index: Int, on: Bool, running: Bool, offered: Bool = false}

# One virtio device of the board: its name in the machine description and its
# block model.
type Slot = {id: Str, model: devices.Model}

# One queue whose retry the board scheduled itself.
type Pending = {device: Int, queue: Int}

# The machine: the framework VM, guest RAM, the serial port state, the CPUs and
# the virtio devices with their transports.
type Board = {vm: hvf.Vm, memory: guest.Memory, uart: uart.Uart, cpus: List[Cpu], slots: List[Slot], bus: List[transport.Transport], pending: List[Pending] = [], lines: List[Int] = []}

# What one handled event leaves: the board and the monitor's exit status, if the
# machine ended.
type Turn = {board: Board, status: Int? = null}

# The board and the value of one device access.
type Acted = {board: Board, value: Int}

# One descriptor to poll and the events wanted on it.
type Wait = {fd: Int, events: List[Str]}

# The standard input of the monitor: the console, when it is the terminal.
const CONSOLE = 0

# The monitor between two events: the API control state, the board and the log.
type Monitor = {control: routes.Control, server: server.Server?, board: Board?, log: log.Log, console: Bool}

# What one handled event of the monitor leaves.
type Turned = {monitor: Monitor, status: Int? = null}

pure with_cpu(cpus: List[Cpu], index: Int, cpu: Cpu) -> List[Cpu] {
  [if at == index { cpu } else { cpus[at] } for at in range(cpus.len())]
}

pure with_slot(slots: List[Slot], index: Int, model: devices.Model) -> List[Slot] {
  [if at == index { {...slots[at], model} } else { slots[at] } for at in range(slots.len())]
}

pure with_bus(bus: List[transport.Transport], index: Int, changed: transport.Transport) -> List[transport.Transport] {
  [if at == index { changed } else { bus[at] } for at in range(bus.len())]
}

pure masked(value: Int, size: Int) -> Int {
  if size >= 8 { value } else { value.word_and(1.word_shl(size * 8) - 1) }
}

pure extended(value: Int, size: Int, signed: Bool) -> Int {
  if !signed { return value }
  let bits = size * 8
  value.word_shl(64 - bits).word_sar(64 - bits)
}

# The general register with this number, 0 to 30. 31 is the zero register.
pure gpreg(index: Int) -> darwin.HvReg {
  match index {
    0 => .X0
    1 => .X1
    2 => .X2
    3 => .X3
    4 => .X4
    5 => .X5
    6 => .X6
    7 => .X7
    8 => .X8
    9 => .X9
    10 => .X10
    11 => .X11
    12 => .X12
    13 => .X13
    14 => .X14
    15 => .X15
    16 => .X16
    17 => .X17
    18 => .X18
    19 => .X19
    20 => .X20
    21 => .X21
    22 => .X22
    23 => .X23
    24 => .X24
    25 => .X25
    26 => .X26
    27 => .X27
    28 => .X28
    29 => .X29
    else => .X30
  }
}

proc read_x(vcpu: hvf.Vcpu, index: Int) -> Result[Int, Error] {
  if index == 31 { return Ok(0) }
  hvf.get_reg(vcpu, gpreg(index))
}

proc write_x(vcpu: hvf.Vcpu, index: Int, value: Int) -> Result[Unit, Error] {
  if index == 31 { return Ok(()) }
  hvf.set_reg(vcpu, gpreg(index), value)
}

proc skip(vcpu: hvf.Vcpu) -> Result[Unit, Error] {
  let pc = hvf.get_reg(vcpu, .PC)?
  hvf.set_reg(vcpu, .PC, pc + 4)
}

# Copies a file into guest RAM at address.
proc store_file(file: FsFile, ram: guest.Memory, address: Int, size: Int) -> Result[Unit, Error] {
  var done = 0
  while done < size {
    let want = if size - done < CHUNK { size - done } else { CHUNK }
    let part = file.read_at(done, want)?
    if part.is_empty() { return Err(errors.VmmError.Invalid("the initrd shrank while loading")) }
    guest.write(ram, address + done, part)?
    done += part.len()
  }
  Ok(())
}

# Writes bytes from the guest to the serial port, raising its interrupt line
# when the port asks. The ns16550a sits in the MMIO window at its register offsets.
proc serial(board: Board, address: Int, size: Int, write: Bool, value: Int) -> Result[Acted, Error] {
  let offset = (address - layout.UART) % 8
  let step = if write { uart.write(board.uart, offset, value % 256) } else { uart.read(board.uart, offset) }
  let after = {...board, uart: step.state}
  if !step.output.is_empty() {
    io.write_stdout_bytes(step.output)
    io.flush_stdout()
  }
  if let level = step.line_level {
    hvf.set_spi(after.vm, layout.SPI_BASE + layout.SERIAL_GSI, level)?
  }
  let read = if step.value.is_empty() { 0 } else { bytes.unpack_le(step.value, 1, offset: 0)? }
  Ok(Acted(board: after, value: if write { 0 } else { read }))
}

# A guest access to the MMIO window: the ns16550a serial port, the PL031 RTC
# (reads zero) and nothing else.
# A full batch can end before the device observes an empty queue and rearms
# EVENT_IDX. Keep one retry per queue, in arrival order across devices.
pure schedule(pending: List[Pending], device: Int, before: List[ring.Queue], after: List[ring.Queue]) -> Result[List[Pending], Error] {
  if before.len() != after.len() { return Err(errors.VmmError.State("device changed its queue count")) }
  var next = [item for item in pending if item.device != device or after[item.queue].ready]
  for number in range(after.len()) {
    let queue = after[number]
    let consumed = (queue.next_available - before[number].next_available + 65536) % 65536
    let item = Pending(device:, queue: number)
    if consumed > before[number].size { return Err(errors.VmmError.State("device exceeded its queue service limit")) }
    if queue.ready and consumed > 0 and consumed == before[number].size and item not in next { next += [item] }
  }
  Ok(next)
}

# Raises the SPI line of a virtio device. The framework samples a line when a
# processor enters the guest: one that drops before then loses the interrupt and
# one still up at a later entry raises it again. So it stays up until the driver
# acknowledges the status or the only processor leaves the guest having taken the
# interrupt. No time limit is safe: an entry can come late on a busy host.
proc raise_line(board: Board, device: Int) -> Result[Board, Error] {
  hvf.set_spi(board.vm, layout.virtio_intid(device), true)?
  Ok({
    ...board, lines: if device in board.lines { board.lines } else { [@board.lines, device] },
    cpus: [{...cpu, offered: false} for cpu in board.cpus],
  })
}

# Applies what a served device left: the model, its queues in the transport and,
# when it used buffers, the interrupt line.
proc served(board: Board, device: Int, before: List[ring.Queue], done: devices.Served) -> Result[Board, Error] {
  let pending = schedule(board.pending, device, before, done.queues)?
  let changed = {...board.bus[device], queues: done.queues}
  let bus = with_bus(board.bus, device, if done.interrupts.is_empty() { changed } else { transport.interrupted(changed) })
  let updated = {...board, slots: with_slot(board.slots, device, done.model), pending, bus}
  if done.interrupts.is_empty() { return Ok(updated) }
  raise_line(updated, device)
}

proc lower_lines(board: Board) -> Result[Board, Error] {
  for device in board.lines { hvf.set_spi(board.vm, layout.virtio_intid(device), false)? }
  Ok({...board, lines: []})
}

# The board after a processor left the guest. A processor that entered with the
# lines up and has interrupts enabled took them. Which processor an SPI goes to is
# the guest's choice, so this tells nothing when there are several.
proc left(board: Board, index: Int) -> Result[Board, Error] {
  let cpu = board.cpus[index]
  let after = {...board, cpus: with_cpu(board.cpus, index, {...cpu, running: false})}
  if board.lines.is_empty() or board.cpus.len() != 1 or !cpu.offered { return Ok(after) }
  if hvf.get_reg(cpu.vcpu, .CPSR)?.word_and(IRQ_MASKED) != 0 { return Ok(after) }
  lower_lines(after)
}

# Serves one queue of a device the driver notified.
proc notify(board: Board, device: Int, queue: Int) -> Result[Board, Error] {
  let before = board.bus[device].queues
  let done = devices.notify(board.slots[device].model, before, board.memory, queue)?
  served(board, device, before, done)
}

# Serves a host descriptor of a device that became ready.
proc device_ready(board: Board, device: Int, fd: Int, events: List[Str]) -> Result[Board, Error] {
  let before = board.bus[device].queues
  let done = devices.ready(board.slots[device].model, before, board.memory, fd, events)?
  served(board, device, before, done)
}

# The board after a transport event: activation validates the configured queues,
# a reset restores the model and drops its retries, a notification serves a queue.
proc after_event(board: Board, device: Int, event: transport.Event) -> Result[Board, Error] {
  match event {
    transport.Nothing => Ok(board)
    transport.Activate => {
      for queue in board.bus[device].queues {
        if queue.ready {
          if let Err(_) = ring.validate(queue, board.memory.ranges) {
            return Ok({...board, bus: with_bus(board.bus, device, transport.failed(board.bus[device]))})
          }
        }
      }
      match devices.activate(board.slots[device].model, board.bus[device].accepted) {
        Ok(model) => Ok({...board, slots: with_slot(board.slots, device, model)})
        Err(_) => Ok({...board, bus: with_bus(board.bus, device, transport.failed(board.bus[device]))})
      }
    }
    transport.Reset => {
      let reset = devices.reset(board.slots[device].model)?
      Ok({...board, slots: with_slot(board.slots, device, reset), pending: [item for item in board.pending if item.device != device]})
    }
    transport.Notify(queue) => notify(board, device, queue)
  }
}

# The little-endian bytes of a guest value of size bytes.
pure pack_guest(value: Int, size: Int) -> Result[Bytes, Error] {
  if size == 8 { bytes.pack_signed(value, 8, "little") } else { bytes.pack_le(masked(value, size), size) }
}

# A guest access to the virtio-mmio frames.
proc virtio_access(board: Board, device: Int, offset: Int, size: Int, write: Bool, value: Int) -> Result[Acted, Error] {
  if write {
    let done = transport.write(board.bus[device], offset, pack_guest(value, size)?)?
    let updated = {...board, bus: with_bus(board.bus, device, done.transport)}
    let after = after_event(updated, device, done.event)?
    if device in after.lines and after.bus[device].interrupt == 0 {
      hvf.set_spi(after.vm, layout.virtio_intid(device), false)?
      return Ok(Acted(board: {...after, lines: [line for line in after.lines if line != device]}, value: 0))
    }
    return Ok(Acted(board: after, value: 0))
  }
  let data = transport.read(board.bus[device], devices.configuration(board.slots[device].model), offset, size)?
  if data.len() < size { return Ok(Acted(board: board, value: 0)) }
  Ok(Acted(board: board, value: bytes.unpack_le(data, size, offset: 0)?))
}

proc mmio(board: Board, address: Int, size: Int, write: Bool, value: Int) -> Result[Acted, Error] {
  if address >= layout.UART and address < layout.UART + layout.DEVICE_SIZE {
    return serial(board, address, size, write, value)
  }
  let frames = board.slots.len() * layout.VIRTIO_SIZE
  if address >= layout.VIRTIO and address < layout.VIRTIO + frames {
    let device = (address - layout.VIRTIO) / layout.VIRTIO_SIZE
    let offset = (address - layout.VIRTIO) % layout.VIRTIO_SIZE
    return virtio_access(board, device, offset, size, write, value)
  }
  Ok(Acted(board: board, value: 0))
}

proc data_abort(board: Board, index: Int, fault: hvf.Fault) -> Result[Turn, Error] {
  let vcpu = board.cpus[index].vcpu
  let syndrome = fault.syndrome
  # A cache maintenance instruction has nothing to do for a device.
  if syndrome.word_shr(8).word_and(1) == 1 {
    skip(vcpu)?
    return Ok(Turn(board: board))
  }
  if syndrome.word_shr(24).word_and(1) == 0 {
    return Err(errors.VmmError.Guest("a data abort the instruction does not describe"))
  }
  let size = 1.word_shl(syndrome.word_shr(22).word_and(3))
  let write = syndrome.word_shr(6).word_and(1) == 1
  let target = syndrome.word_shr(16).word_and(31)
  let signed = syndrome.word_shr(21).word_and(1) == 1
  let wide = syndrome.word_shr(15).word_and(1) == 1
  let address = fault.physical_address
  if write {
    let raw = read_x(vcpu, target)?
    let acted = mmio(board, address, size, true, masked(raw, size))?
    skip(vcpu)?
    return Ok(Turn(board: acted.board))
  }
  let acted = mmio(board, address, size, false, 0)?
  var value = extended(acted.value, size, signed)
  if !wide { value = value.word_and(4294967295) }
  write_x(vcpu, target, value)?
  skip(vcpu)?
  Ok(Turn(board: acted.board))
}

# PSCI over HVC. x0 names the function; the answer goes back in x0.
proc psci(board: Board, index: Int) -> Result[Turn, Error] {
  let cpu = board.cpus[index]
  let vcpu = cpu.vcpu
  let function = read_x(vcpu, 0)?
  let a1 = read_x(vcpu, 1)?
  let a2 = read_x(vcpu, 2)?
  let a3 = read_x(vcpu, 3)?
  # Hypervisor.framework leaves PC after the HVC instruction, so the answer
  # resumes at the next instruction without a skip.
  var result = -1
  var moved = board
  if function == PSCI_VERSION_FN or function == SMCCC_VERSION_FN {
    result = PSCI_VERSION_VALUE
  } else if function == PSCI_SYSTEM_OFF or function == PSCI_SYSTEM_RESET {
    return Ok(Turn(board: board, status: 0))
  } else if function == PSCI_MIGRATE_INFO_TYPE {
    result = 2
  } else if function == PSCI_CPU_OFF {
    moved = {...board, cpus: with_cpu(board.cpus, index, {...cpu, on: false})}
    return Ok(Turn(board: moved))
  } else if function == PSCI_CPU_ON_64 or function == PSCI_CPU_ON_32 {
    let target = a1.word_and(16777215)
    if target >= moved.cpus.len() {
      result = -2
    } else if moved.cpus[target].on {
      result = -4
    } else {
      let other = moved.cpus[target].vcpu
      hvf.set_reg(other, .PC, a2)?
      hvf.set_reg(other, .X0, a3)?
      hvf.set_reg(other, .CPSR, EL1H_MASKED)?
      hvf.set_sys(other, .SctlrEl1, SCTLR_RESET)?
      moved = {...moved, cpus: with_cpu(moved.cpus, target, {...moved.cpus[target], on: true, running: false})}
      result = 0
    }
  } else if function == PSCI_AFFINITY_INFO_64 or function == PSCI_AFFINITY_INFO_32 {
    let target = a1.word_and(16777215)
    if target >= moved.cpus.len() {
      result = -2
    } else {
      result = if moved.cpus[target].on { 0 } else { 1 }
    }
  } else if function == PSCI_FEATURES {
    let known = a1 in [PSCI_VERSION_FN, PSCI_CPU_OFF, PSCI_CPU_ON_64, PSCI_CPU_ON_32, PSCI_AFFINITY_INFO_64, PSCI_AFFINITY_INFO_32,
                       PSCI_MIGRATE_INFO_TYPE, PSCI_SYSTEM_OFF, PSCI_SYSTEM_RESET, PSCI_FEATURES, SMCCC_VERSION_FN]
    result = if known { 0 } else { -1 }
  }
  hvf.set_reg(vcpu, .X0, result)?
  Ok(Turn(board: moved))
}

proc exception(board: Board, index: Int, fault: hvf.Fault) -> Result[Turn, Error] {
  let vcpu = board.cpus[index].vcpu
  let ec = fault.syndrome.word_shr(26).word_and(63)
  if ec == EC_HVC64 { return psci(board, index) }
  if ec == EC_WFI_WFE {
    skip(vcpu)?
    return Ok(Turn(board: board))
  }
  if ec == EC_SYSRG_TRAP {
    # Reading a system register the framework does not hold reads zero.
    let target = fault.syndrome.word_shr(5).word_and(31)
    if fault.syndrome.word_and(1) == 1 { write_x(vcpu, target, 0)? }
    skip(vcpu)?
    return Ok(Turn(board: board))
  }
  if ec == EC_DATA_ABORT { return data_abort(board, index, fault) }
  if ec == EC_INSTRUCTION_ABORT {
    return Err(errors.VmmError.Guest(f"instruction abort at {fault.virtual_address}"))
  }
  Err(errors.VmmError.Guest(f"unexpected exception class {ec} syndrome {fault.syndrome}"))
}

proc step(board: Board, index: Int, exit: hvf.Exit) -> Result[Turn, Error] {
  match exit {
    hvf.VtimerActivated => {
      hvf.allow_vtimer(board.cpus[index].vcpu)?
      Ok(Turn(board: board))
    }
    hvf.Canceled => Ok(Turn(board:))
    hvf.Unknown => Err(errors.VmmError.Host("the framework left the guest for an unknown reason"))
    hvf.Exception(fault) => exception(board, index, fault)
  }
}

proc prepare(vcpu: hvf.Vcpu, index: Int, entry: Int, fdt: Int) -> Result[Cpu, Error] {
  hvf.set_sys(vcpu, .MpidrEl1, MPIDR_CORE.word_or(index))?
  hvf.set_sys(vcpu, .SctlrEl1, SCTLR_RESET)?
  hvf.set_reg(vcpu, .CPSR, EL1H_MASKED)?
  if index == 0 {
    hvf.set_reg(vcpu, .PC, entry)?
    hvf.set_reg(vcpu, .X0, fdt)?
    hvf.set_reg(vcpu, .X1, 0)?
    hvf.set_reg(vcpu, .X2, 0)?
    hvf.set_reg(vcpu, .X3, 0)?
  }
  Ok(Cpu(vcpu:, index:, on: index == 0, running: false))
}

# Boots the machine described by the configuration: RAM, kernel, initrd, device
# tree, GIC and the first processor. Every other processor waits for PSCI CPU_ON.
# Opens the devices of a machine in the order the guest finds them: drives as
# block devices and the vsock. The caller owns the opened ones when one fails.
proc open_slots(described: machine.Machine) -> Result[List[Slot], Error] {
  let wanted = described.drives.len() + (if described.vsock != null { 1 } else { 0 })
  if wanted > layout.VIRTIO_DEVICES { return Err(errors.VmmError.Invalid("too many devices")) }
  let opening = devices.open_all(described)
  let slots = [Slot(id: item.id, model: item.model) for item in opening.opened]
  if let problem = opening.failure {
    var cleanup: List[Error] = []
    for slot in slots {
      if let Err(failure) = devices.close(slot.model) { cleanup += [failure] }
    }
    if cleanup.is_empty() { return Err(problem) }
    return Err(errors.VmmError.Host(errors.combined(problem, cleanup)), cause: problem)
  }
  Ok(slots)
}

proc build(described: machine.Machine) -> Result[Board, Error] {
  guard let boot = described.boot else { return Err(errors.VmmError.Invalid("no boot source")) }
  # Network interfaces have no device model on Apple Silicon yet; the vsock is served.
  if !described.interfaces.is_empty() { return Err(errors.VmmError.Unsupported("network interfaces on Apple Silicon")) }
  let most = hvf.max_vcpus()?
  let limit = if most < layout.MAX_VCPUS { most } else { layout.MAX_VCPUS }
  if described.vcpus < 1 or described.vcpus > limit {
    return Err(errors.VmmError.Unsupported(f"processor count {described.vcpus} exceeds {limit}"))
  }
  let size = described.memory / PAGE * PAGE
  if size < layout.SYSTEM_MEM * 2 + layout.FDT_SIZE or size > layout.RAM_LIMIT {
    return Err(errors.VmmError.Invalid(f"memory size {described.memory} bytes"))
  }
  let ram = layout.memory(p".", size)?
  let slots = match open_slots(described) {
    Ok(opened) => opened
    Err(problem) => {
      let _ = guest.release(ram)
      return Err(problem)
    }
  }
  let bus = [transport.fresh(devices.type_number(slot.model), devices.features(slot.model), devices.queue_count(slot.model)) for slot in slots]
  var vm: hvf.Vm? = null
  var vcpus: List[hvf.Vcpu] = []
  var cpus: List[Cpu] = []
  let built = try {
    let created = hvf.create()?
    vm = created
    hvf.map_memory(created, ram.map, 0, size, layout.RAM_BASE)?
    hvf.create_gic(created, described.vcpus)?
    let kernel = fs.open_file(boot.kernel, writable: false)?
    defer kernel.close()?
    let placed = image.load(kernel, ram)?
    var initrd_start = 0
    var initrd_size = 0
    if let path = boot.initrd {
      let file = fs.open_file(path, writable: false)?
      defer file.close()?
      let length = file.size()?
      let rounded = (length + 4095) / 4096 * 4096
      let start = layout.fdt_address(size) - rounded
      if start < placed.end { Err(errors.VmmError.Invalid("the initrd does not fit below the device tree"))? }
      store_file(file, ram, start, length)?
      initrd_start = start
      initrd_size = length
    }
    let fdt = layout.fdt_address(size)
    let tree = board.encode(described.vcpus, size, boot.arguments, initrd_start, initrd_size, devices: slots.len())?
    guest.write(ram, fdt, tree)?
    for index in range(described.vcpus) {
      let vcpu = hvf.add_vcpu(created)?
      vcpus += [vcpu]
      cpus += [prepare(vcpu, index, placed.entry, fdt)?]
    }
    Board(vm: created, memory: ram, uart: uart.Uart(), cpus: cpus, slots: slots, bus: bus)
  }
  match built {
    Ok(board) => Ok(board)
    Err(problem) => {
      # A failed Start leaves the monitor alive, so everything built so far is
      # released here in reverse ownership order.
      var cleanup: List[Error] = []
      for vcpu in vcpus {
        if let Err(failure) = hvf.destroy_vcpu(vcpu) { cleanup += [failure] }
      }
      if let created = vm {
        if let Err(failure) = hvf.destroy(created) { cleanup += [failure] }
      }
      for slot in slots {
        if let Err(failure) = devices.close(slot.model) { cleanup += [failure] }
      }
      if let Err(failure) = guest.release(ram) { cleanup += [failure] }
      if cleanup.is_empty() { return Err(problem) }
      Err(errors.VmmError.Host(errors.combined(problem, cleanup)), cause: problem)
    }
  }
}

pure refusal(problem: Error) -> http.Response {
  let number = problem.errno ?? 0
  if problem is errors.VmmError.Unsupported { return routes.refused(501, "unsupported") }
  if problem is errors.VmmError.Invalid { return routes.refused(422, "malformed") }
  routes.refused(500, "io_error")
}

proc answer(monitor: Monitor, pending: server.Pending, response: http.Response, terminal = false) -> Result[Monitor, Error] {
  let severity = if response.status >= 400 { log.Failure } else { log.Notice }
  log.record(monitor.log, severity, f"{pending.request.method} {pending.request.path}: {response.status}")
  guard let api = monitor.server else { return Ok(monitor) }
  Ok({...monitor, server: server.answer(api, pending.fd, response, terminal)?})
}

# Stops every processor so that the board state is complete.
proc quiesce(monitor: Monitor) -> Result[Monitor, Error] {
  guard let machine = monitor.board else { return Err(errors.VmmError.State("the machine has not started")) }
  hvf.stop(machine.vm)?
  var board = machine
  for index in range(board.cpus.len()) {
    let cpu = board.cpus[index]
    if cpu.running {
      let exit = hvf.take_exit(cpu.vcpu)?
      let turned = step(left(board, index)?, index, exit)?
      board = turned.board
    }
  }
  Ok({...monitor, board: board})
}

# Performs an effect of the API. Snapshots and drives are not on this board yet.
# The board with the backing of a drive swapped: the new file is opened first,
# the device line pulses for the configuration change and the generation moves.
type Swapped = {board: Board, previous: devices.Model}

proc replace_drive(board: Board, id: Str, path: Path) -> Result[Swapped, Error] {
  for index in range(board.slots.len()) {
    if board.slots[index].id == id {
      let previous = board.slots[index].model
      let opened = devices.open_replacement(previous, path)?
      let bus = with_bus(board.bus, index, transport.reconfigured(board.bus[index]))
      let changed = raise_line({...board, slots: with_slot(board.slots, index, opened), bus: bus}, index)?
      return Ok(Swapped(board: changed, previous: previous))
    }
  }
  Err(errors.VmmError.Invalid(f"no drive {id}"))
}

proc perform(monitor: Monitor, effect: routes.Effect) -> Result[Monitor, Error] {
  match effect {
    routes.Start => Ok({...monitor, board: build(monitor.control.machine)?})
    routes.Pause => quiesce(monitor)
    routes.Resume => Ok(monitor)
    routes.ChangeLog(change) => Ok({...monitor, log: log.change(monitor.log, change.path, change.level, change.show_level, change.show_origin)?})
    routes.Create(_) => Err(errors.VmmError.Unsupported("snapshots on Apple Silicon"))
    routes.Load(_) => Err(errors.VmmError.Unsupported("snapshots on Apple Silicon"))
    routes.ReplaceDrive(change) => {
      guard let machine = monitor.board else { return Err(errors.VmmError.State("the machine has not started")) }
      let swapped = replace_drive(machine, change.id, change.path)?
      if let Err(problem) = devices.close(swapped.previous) {
        log.cleanup(monitor.log, "closing retired backing", problem, "platform/hvf/arm64.xsh")
      }
      let drives = [if drive.id == change.id { {...drive, path: change.path} } else { drive } for drive in monitor.control.machine.drives]
      Ok({...monitor, board: swapped.board, control: {...monitor.control, machine: {...monitor.control.machine, drives: drives}}})
    }
  }
}

proc serve_request(monitor: Monitor, pending: server.Pending) -> Result[Turned, Error] {
  guard let native = routes.snapshot(pending.request) else {
    return Ok(Turned(monitor: answer(monitor, pending, routes.refused(400, "invalid_request"))?))
  }
  if native != null {
    return Ok(Turned(monitor: answer(monitor, pending, routes.refused(501, "unsupported"))?))
  }
  let handled = routes.handle(monitor.control, pending.request)?
  let before = {...monitor, control: handled.control}
  match handled.decision {
    routes.Reply(response) => Ok(Turned(monitor: answer(before, pending, response)?))
    routes.Perform(effect) => {
      let outcome = perform(before, effect)
      let after = outcome ?? before
      let failure = match outcome { Ok(_) => null, Err(problem) => problem.message }
      let completed = routes.completed(after.control, effect, failure)?
      let answered = answer({...after, control: completed.control}, pending, completed.response, completed.ends)?
      Ok(Turned(monitor: answered, status: if completed.ends { FAILED } else { null }))
    }
  }
}

proc close_monitor(monitor: Monitor) {
  if let machine = monitor.board {
    for cpu in machine.cpus { let _ = hvf.destroy_vcpu(cpu.vcpu) }
    let _ = hvf.destroy(machine.vm)
    for slot in machine.slots { let _ = devices.close(slot.model) }
    let _ = guest.release(machine.memory)
  }
  if let api = monitor.server { let _ = server.close(api) }
  let _ = log.close(monitor.log)
}

proc configuration_text(path: Path) -> Result[Str, Error] {
  let file = fs.open_file(path.resolve()?, writable: false)?
  defer file.close()?
  let size = file.size()?
  if size > 1048576 { return Err(errors.VmmError.Invalid("configuration exceeds 1 MiB")) }
  let bytes = file.read_at(0, size + 1)?
  if bytes.len() != size { return Err(errors.VmmError.Invalid("configuration changed while reading")) }
  bytes.utf8()
}

## Runs the arm64 monitor for the parsed arguments and returns the exit status.
## PCI is an x86 board: --enable-pci refuses here instead of being ignored.
export proc serve(options: arguments.Options) -> Result[Int, Error] {
  # There is no parent-death signal on Apple Silicon: remember the parent
  # before any startup work so a parent that dies during it is noticed, and
  # poll a bounded time so the change is seen at all.
  let parent = process.parent_pid()?
  if options.pci { return Err(errors.VmmError.Unsupported("PCI on Apple Silicon")) }
  if options.snapshots != null { return Err(errors.VmmError.Unsupported("snapshots on Apple Silicon")) }
  let journal = log.change(log.Log(id: options.id, level: log.Off), options.log, log.threshold(options.level)?)?
  var opened: server.Server? = null
  if let path = options.socket {
    match server.open(path, options.payload) {
      Ok(api) => { opened = api }
      Err(problem) => {
        let _ = log.close(journal)
        return Err(problem)
      }
    }
  }
  let described = if let path = options.configuration { config.decode(configuration_text(path)?)? } else { machine.Machine() }
  var current = Monitor(
    control: routes.Control(id: options.id, phase: routes.Configuring, machine: described),
    server: opened, board: null, log: journal, console: true,
  )
  defer close_monitor(current)
  if options.configuration != null {
    let started = perform(current, routes.Start)?
    let done = routes.completed(started.control, routes.Start, null)?
    current = {...started, control: done.control}
  }
  while true {
    if process.parent_pid()? != parent { return Ok(FAILED) }
    if current.control.phase == routes.Running {
      guard let machine = current.board else { return Err(errors.VmmError.State("the machine has not started")) }
      if !machine.pending.is_empty() {
        let item = machine.pending[0]
        let rest = {...machine, pending: machine.pending[1..]}
        let served = if transport.active(rest.bus[item.device]) { notify(rest, item.device, item.queue)? } else { rest }
        current = {...current, board: served}
        continue
      }
      var resumed = machine.cpus
      for index in range(machine.cpus.len()) {
        let cpu = machine.cpus[index]
        if cpu.on and !cpu.running {
          hvf.resume(cpu.vcpu)?
          resumed = with_cpu(resumed, index, {...cpu, running: true, offered: true})
        }
      }
      current = {...current, board: {...machine, cpus: resumed}}
    }
    var waits: List[Wait] = []
    if let api = current.server {
      for interest in server.interests(api) { waits += [Wait(fd: interest.fd, events: interest.events)] }
    }
    if current.control.phase == routes.Running {
      if let machine = current.board {
        for cpu in machine.cpus {
          if cpu.running { waits += [Wait(fd: cpu.vcpu.exited, events: ["readable"])] }
        }
        if current.console and uart.room(machine.uart) > 0 { waits += [Wait(fd: CONSOLE, events: ["readable"])] }
        for index in range(machine.slots.len()) {
          if !transport.active(machine.bus[index]) { continue }
          for interest in devices.interests(machine.slots[index].model, machine.bus[index].queues) {
            waits += [Wait(fd: interest.fd, events: interest.events)]
          }
        }
      }
    }
    if waits.is_empty() { return Err(errors.VmmError.State("no processor can run")) }
    let ready = unix.poll_fds(waits, timeout: 1000ms)?
    for entry in ready {
      if let api = current.server {
        var from_api = false
        for interest in server.interests(api) { if interest.fd == entry.fd { from_api = true } }
        if from_api {
          let polled = server.ready(api, entry.fd)?
          var inner: Monitor = {...current, server: polled.server}
          for pending in polled.requests {
            let turned = serve_request(inner, pending)?
            inner = turned.monitor
            if let status = turned.status { return Ok(status) }
          }
          current = inner
          continue
        }
      }
      if current.control.phase == routes.Running {
        if let machine = current.board {
          var from_device = false
          for index in range(machine.slots.len()) {
            if !transport.active(machine.bus[index]) { continue }
            for interest in devices.interests(machine.slots[index].model, machine.bus[index].queues) {
              if interest.fd == entry.fd {
                from_device = true
                let updated = device_ready(machine, index, entry.fd, entry.events)?
                current = {...current, board: updated}
              }
            }
          }
          if from_device { continue }
        }
      }
      if entry.fd == CONSOLE and current.console and current.control.phase == routes.Running {
        if let machine = current.board {
          let data = unix.read_fd(CONSOLE, uart.room(machine.uart))?
          if data.is_empty() {
            current = {...current, console: false}
          } else {
            let typed = uart.received(machine.uart, data)
            if let level = typed.line_level { hvf.set_spi(machine.vm, layout.SPI_BASE + layout.SERIAL_GSI, level)? }
            current = {...current, board: {...machine, uart: typed.state}}
          }
        }
        continue
      }
      if let machine = current.board {
        for index in range(machine.cpus.len()) {
          let cpu = machine.cpus[index]
          if cpu.running and cpu.vcpu.exited == entry.fd {
            let exit = hvf.take_exit(cpu.vcpu)?
            let turned = step(left(machine, index)?, index, exit)?
            current = {...current, board: turned.board}
            if let status = turned.status { return Ok(status) }
            break
          }
        }
      }
    }
  }
  Ok(FAILED)
}
