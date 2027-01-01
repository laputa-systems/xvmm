##! The AArch64 monitor on Apple Silicon Hypervisor.framework: one machine that
##! boots an arm64 Linux Image or the probe image from the board's device tree,
##! with an ns16550a serial port and a PL031 RTC in the MMIO window, a GICv3 and
##! the architected timer, and PSCI over HVC. Started with --no-api --config-file.

use api.arguments
use api.config
use boot.arm64.board
use boot.arm64.image
use boot.arm64.layout
use contracts.errors
use contracts.machine
use devices.serial.uart
use host.hvf
use memory.guest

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

# One virtual CPU of the board: its framework handle, whether it is powered on
# and whether it has a run in flight whose exit is not yet taken.
type Cpu = {vcpu: hvf.Vcpu, index: Int, on: Bool, running: Bool}

# The machine: the framework VM, guest RAM, the serial port state and the CPUs.
type Board = {vm: hvf.Vm, memory: guest.Memory, uart: uart.Uart, cpus: List[Cpu]}

# What one handled event leaves: the board and the monitor's exit status, if the
# machine ended.
type Turn = {board: Board, status: Int? = null}

# The board and the value of one device access.
type Acted = {board: Board, value: Int}

# One descriptor to poll and the events wanted on it.
type Wait = {fd: Int, events: List[Str]}

pure with_cpu(cpus: List[Cpu], index: Int, cpu: Cpu) -> List[Cpu] {
  [if at == index { cpu } else { cpus[at] } for at in range(cpus.len())]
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
proc mmio(board: Board, address: Int, size: Int, write: Bool, value: Int) -> Result[Acted, Error] {
  if address >= layout.UART and address < layout.UART + layout.DEVICE_SIZE {
    return serial(board, address, size, write, value)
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
proc build(described: machine.Machine) -> Result[Board, Error] {
  guard let boot = described.boot else { return Err(errors.VmmError.Invalid("no boot source")) }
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
  let vm = hvf.create()?
  hvf.map_memory(vm, ram.map, 0, size, layout.RAM_BASE)?
  hvf.create_gic(vm, described.vcpus)?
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
    if start < placed.end { return Err(errors.VmmError.Invalid("the initrd does not fit below the device tree")) }
    store_file(file, ram, start, length)?
    initrd_start = start
    initrd_size = length
  }
  let fdt = layout.fdt_address(size)
  let tree = board.encode(described.vcpus, size, boot.arguments, initrd_start, initrd_size)?
  guest.write(ram, fdt, tree)?
  var cpus: List[Cpu] = []
  for index in range(described.vcpus) {
    let vcpu = hvf.add_vcpu(vm)?
    cpus += [prepare(vcpu, index, placed.entry, fdt)?]
  }
  Ok(Board(vm:, memory: ram, uart: uart.Uart(), cpus:))
}

# Runs the machine until it shuts down and returns the monitor's exit status.
proc spin(start: Board) -> Result[Int, Error] {
  var board = start
  while true {
    var resumed = board.cpus
    for index in range(board.cpus.len()) {
      let cpu = board.cpus[index]
      if cpu.on and !cpu.running {
        hvf.resume(cpu.vcpu)?
        resumed = with_cpu(resumed, index, {...cpu, running: true})
      }
    }
    board = {...board, cpus: resumed}
    var waits: List[Wait] = []
    for cpu in board.cpus {
      if cpu.running { waits += [{fd: cpu.vcpu.exited, events: ["readable"]}] }
    }
    if waits.is_empty() { return Err(errors.VmmError.State("no processor can run")) }
    let ready = unix.poll_fds(waits)?
    for entry in ready {
      for index in range(board.cpus.len()) {
        let cpu = board.cpus[index]
        if cpu.running and cpu.vcpu.exited == entry.fd {
          let exit = hvf.take_exit(cpu.vcpu)?
          board = {...board, cpus: with_cpu(board.cpus, index, {...cpu, running: false})}
          let turned = step(board, index, exit)?
          board = turned.board
          if let status = turned.status { return Ok(status) }
        }
      }
    }
  }
  Ok(FAILED)
}

proc close(board: Board) {
  for cpu in board.cpus {
    let _ = hvf.destroy_vcpu(cpu.vcpu)
  }
  let _ = hvf.destroy(board.vm)
  let _ = guest.release(board.memory)
}

proc configuration(options: arguments.Options) -> Result[Str, Error] {
  guard let path = options.configuration else { return Err(errors.VmmError.Invalid("--no-api needs --config-file")) }
  let file = fs.open_file(path.resolve()?, writable: false)?
  defer file.close()?
  let size = file.size()?
  if size > 1048576 { return Err(errors.VmmError.Invalid("configuration exceeds 1 MiB")) }
  let bytes = file.read_at(0, size + 1)?
  if bytes.len() != size { return Err(errors.VmmError.Invalid("configuration changed while reading")) }
  bytes.utf8()
}

## Runs the arm64 monitor for the parsed arguments and returns the exit status.
export proc serve(words: List[Str]) -> Result[Int, Error] {
  let options = arguments.parse(words)?
  if let message = options.message {
    print (message)
    return Ok(0)
  }
  if options.socket != null {
    return Err(errors.VmmError.Unsupported("the API socket on Apple Silicon"))
  }
  let described = config.decode(configuration(options)?)?
  let board = build(described)?
  let status = match spin(board) {
    Ok(status) => status
    Err(problem) => {
      close(board)
      return Err(problem)
    }
  }
  close(board)
  Ok(status)
}
