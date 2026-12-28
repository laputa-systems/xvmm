##! Typed access to KVM. The rest of the monitor sees guest addresses, exits and
##! interrupt lines, never a descriptor layout or a host address.

use contracts.errors
use contracts.layout

const API_VERSION = 12
const CAP_USER_MEMORY = 3
const CAP_IMMEDIATE_EXIT = 136
const PAGE = 4096
const PIT_SPEAKER_DUMMY = 1

## A processor: its number, descriptor and mapped run page. exited is readable
## while it has an exit to take.
export type Vcpu = {id: Int, fd: Int, page: SharedMap, exited: Int}

## A VM and its processors, by ascending number.
export type Vm = {kvm: Int, fd: Int, vcpus: List[Vcpu]}

## A port access of count items of width bytes. data_at is where its data lies in the run page.
export type PortAccess = {port: Int, width: Int, count: Int, data_at: Int, data: Bytes = b""}

## An access to an address without guest memory.
export type MemoryAccess = {address: Int, width: Int, data: Bytes = b""}

## Why a processor stopped. Reads are answered with reply before it runs again.
export enum Exit {
  PortRead(PortAccess),
  PortWrite(PortAccess),
  MemoryRead(MemoryAccess),
  MemoryWrite(MemoryAccess),
  Halted,
  Shutdown,
  Failed(Str),
  Running,
}

proc query(fd: Int, request: Int, input: Bytes) -> Result[Int] {
  bytes.unpack_le(linux.ioctl(fd, request, input, 4)?, 4)
}

proc command(fd: Int, request: Int, input: Bytes) {
  let _ = linux.ioctl(fd, request, input, 0)?
}

## Refuses a KVM without the interface this monitor is written against.
export pure require_interface(version: Int, user_memory: Int, immediate_exit: Int, page_length: Int) -> Result[Unit, Error] {
  return Err(errors.VmmError.Unsupported(f"KVM API version {version}")) unless version == API_VERSION
  return Err(errors.VmmError.Unsupported("KVM lacks user memory regions")) unless user_memory == 1
  return Err(errors.VmmError.Unsupported("KVM lacks immediate exit")) unless immediate_exit == 1
  return Err(errors.VmmError.Unsupported(f"vCPU page of {page_length} bytes")) unless page_length >= PAGE and page_length % PAGE == 0
}

## Creates a VM with its interrupt controllers and timer, and no processor or memory.
export proc create(device: Path = p"/dev/kvm") -> Result[Vm, Error] {
  let c = linux.net_constants()
  let kvm = unix.open_fd(device, write: true)?
  let made = try {
    require_interface(
      query(kvm, c.KVM_GET_API_VERSION, b"")?, query(kvm, c.KVM_CHECK_EXTENSION, bytes.pack_le(CAP_USER_MEMORY, 4)?)?,
      query(kvm, c.KVM_CHECK_EXTENSION, bytes.pack_le(CAP_IMMEDIATE_EXIT, 4)?)?, query(kvm, c.KVM_GET_VCPU_MMAP_SIZE, b"")?,
    )
    query(kvm, c.KVM_CREATE_VM, bytes.zero(4)?)?
  }
  let fd = match made {
    Ok(fd) => fd
    Err(failure) => {
      var cleanup: List[Error] = []
      if let Err(problem) = unix.close_fd(kvm) { cleanup += [problem] }
      if cleanup.is_empty() { return Err(failure) }
      return Err(errors.VmmError.Host(errors.combined(failure, cleanup)), cause: failure)
    }
  }
  let setup = try {
    command(fd, c.KVM_SET_TSS_ADDR, bytes.pack_le(layout.TSS, 4)?)?
    command(fd, c.KVM_CREATE_IRQCHIP, b"")?
    command(fd, c.KVM_CREATE_PIT2, bytes.concat([bytes.pack_le(PIT_SPEAKER_DUMMY, 4)?, bytes.zero(60)?]))?
  }
  if let Err(failure) = setup {
    var cleanup: List[Error] = []
    if let Err(problem) = unix.close_fd(fd) { cleanup += [problem] }
    if let Err(problem) = unix.close_fd(kvm) { cleanup += [problem] }
    if cleanup.is_empty() { return Err(failure) }
    return Err(errors.VmmError.Host(errors.combined(failure, cleanup)), cause: failure)
  }
  Ok(Vm(kvm:, fd:, vcpus: []))
}

## Adds the next processor.
export proc add_vcpu(vm: Vm) -> Result[Vm, Error] {
  let id = vm.vcpus.len()
  let fd = query(vm.fd, linux.net_constants().KVM_CREATE_VCPU, bytes.pack_le(id, 4)?)?
  let page = match linux.kvm_map_vcpu(vm.kvm, fd) {
    Ok(page) => page
    Err(failure) => {
      var cleanup: List[Error] = []
      if let Err(problem) = unix.close_fd(fd) { cleanup += [problem] }
      if cleanup.is_empty() { return Err(failure) }
      return Err(errors.VmmError.Host(errors.combined(failure, cleanup)), cause: failure)
    }
  }
  let exited = match linux.kvm_exit_fd(page) {
    Ok(exited) => exited
    Err(failure) => {
      var cleanup: List[Error] = []
      if let Err(problem) = page.close() { cleanup += [problem] }
      if let Err(problem) = unix.close_fd(fd) { cleanup += [problem] }
      if cleanup.is_empty() { return Err(failure) }
      return Err(errors.VmmError.Host(errors.combined(failure, cleanup)), cause: failure)
    }
  }
  Ok({...vm, vcpus: [@vm.vcpus, Vcpu(id:, fd:, page:, exited:)]})
}

## Makes a range of host memory guest memory. Length 0 removes the slot.
export proc map_memory(
  vm: Vm, slot: Int, address: Int, memory: SharedMap, offset: Int, length: Int, log_dirty = false,
) -> Result[Unit, Error] {
  linux.kvm_set_memory(vm.fd, slot, address, memory, offset, length, log_dirty:)
}

## Sets the level of an interrupt line.
export proc set_line(vm: Vm, line: Int, high: Bool) -> Result[Unit, Error] {
  command(vm.fd, linux.net_constants().KVM_IRQ_LINE,
          bytes.concat([bytes.pack_le(line, 4)?, bytes.pack_le(if high { 1 } else { 0 }, 4)?]))
}

## Raises an edge-triggered interrupt.
export proc pulse_line(vm: Vm, line: Int) -> Result[Unit, Error] {
  set_line(vm, line, true)
  set_line(vm, line, false)
}

## Delivers a message-signaled interrupt.
export proc signal(vm: Vm, address: Int, data: Int) -> Result[Unit, Error] {
  command(vm.fd, linux.net_constants().KVM_SIGNAL_MSI,
          bytes.concat([bytes.pack_signed(address, 8, "little")?, bytes.pack_le(data, 4)?, bytes.zero(20)?]))
}

## The processor features KVM can offer: 40-byte kvm_cpuid_entry2 records.
export proc supported_cpuid(vm: Vm) -> Result[Bytes, Error] {
  let c = linux.net_constants()
  let reply = linux.ioctl(vm.kvm, c.KVM_GET_SUPPORTED_CPUID, bytes.concat([bytes.pack_le(256, 4)?, bytes.zero(4)?]), 8 + 256 * 40)?
  let count = bytes.unpack_le(reply, 4)?
  Ok(reply[8..8 + 40 * count])
}

## Gives a processor its features.
export proc set_cpuid(vcpu: Vcpu, entries: Bytes) -> Result[Unit, Error] {
  if entries.len() % 40 != 0 { return Err(errors.VmmError.Invalid("incomplete CPUID entry")) }
  command(vcpu.fd, linux.net_constants().KVM_SET_CPUID2,
          bytes.concat([bytes.pack_le(entries.len() / 40, 4)?, bytes.zero(4)?, entries]))
}

## A model-specific register and its 8-byte value.
export type Msr = {index: Int, value: Bytes}

## Writes model-specific registers; the value is 8 bytes.
export proc set_msrs(vcpu: Vcpu, registers: List[Msr]) -> Result[Unit, Error] {
  for register in registers {
    if register.value.len() != 8 { return Err(errors.VmmError.Invalid("invalid MSR width")) }
  }
  let entries = collect {
    for register in registers {
      yield bytes.concat([bytes.pack_le(register.index, 4)?, bytes.zero(4)?, register.value])
    }
  }
  command(vcpu.fd, linux.net_constants().KVM_SET_MSRS,
          bytes.concat([bytes.pack_le(entries.len(), 4)?, bytes.zero(4)?, @entries]))
}

## struct kvm_regs: rax rbx rcx rdx rsi rdi rsp rbp r8 to r15 rip rflags.
export proc registers(vcpu: Vcpu) -> Result[Bytes, Error] {
  linux.ioctl(vcpu.fd, linux.net_constants().KVM_GET_REGS, b"", 144)
}

## Writes struct kvm_regs.
export proc set_registers(vcpu: Vcpu, value: Bytes) -> Result[Unit, Error] {
  if value.len() != 144 { return Err(errors.VmmError.Invalid("invalid register size")) }
  command(vcpu.fd, linux.net_constants().KVM_SET_REGS, value)
}

## struct kvm_sregs.
export proc special_registers(vcpu: Vcpu) -> Result[Bytes, Error] {
  linux.ioctl(vcpu.fd, linux.net_constants().KVM_GET_SREGS, b"", 312)
}

## Writes struct kvm_sregs.
export proc set_special_registers(vcpu: Vcpu, value: Bytes) -> Result[Unit, Error] {
  if value.len() != 312 { return Err(errors.VmmError.Invalid("invalid special register size")) }
  command(vcpu.fd, linux.net_constants().KVM_SET_SREGS, value)
}

## struct kvm_fpu.
export proc set_fpu(vcpu: Vcpu, value: Bytes) -> Result[Unit, Error] {
  if value.len() != 416 { return Err(errors.VmmError.Invalid("invalid floating point state size")) }
  command(vcpu.fd, linux.net_constants().KVM_SET_FPU, value)
}

## The 1 KiB register page of the local APIC.
export proc local_apic(vcpu: Vcpu) -> Result[Bytes, Error] {
  linux.ioctl(vcpu.fd, linux.net_constants().KVM_GET_LAPIC, b"", 1024)
}

## Writes the register page of the local APIC.
export proc set_local_apic(vcpu: Vcpu, value: Bytes) -> Result[Unit, Error] {
  if value.len() != 1024 { return Err(errors.VmmError.Invalid("invalid local APIC size")) }
  command(vcpu.fd, linux.net_constants().KVM_SET_LAPIC, value)
}

## Lets a processor run, unless it runs already or has an exit to take.
export proc resume(vcpu: Vcpu) -> Result[Unit, Error] {
  linux.kvm_run(vcpu.page)
}

## Takes the exit of a stopped processor, or Running while there is none.
export proc take_exit(vcpu: Vcpu) -> Result[Exit, Error] {
  guard linux.kvm_take_exit(vcpu.page)? else { return Ok(Running) }
  decode(vcpu.page)
}

## Reads an exit from the run page.
export proc decode(page: SharedMap) -> Result[Exit, Error] {
  let head = page.read_at(0, 64)?
  let reason = bytes.unpack_le(head, 4, offset: 8)?
  match reason {
    2 => {
      let data_at = bytes.unpack_le(head, 8, offset: 40)?
      let access = PortAccess(
        port: bytes.unpack_le(head, 2, offset: 34)?, width: bytes.unpack_le(head, 1, offset: 33)?,
        count: bytes.unpack_le(head, 4, offset: 36)?, data_at:,
      )
      if head[32..33] == b"\x01" {
        Ok(PortWrite({...access, data: page.read_at(data_at, access.width * access.count)?}))
      } else {
        Ok(PortRead(access))
      }
    }
    5 => Ok(Halted)
    6 => {
      let access = MemoryAccess(address: bytes.unpack_le(head, 8, offset: 32)?, width: bytes.unpack_le(head, 4, offset: 48)?)
      if head[52..53] == b"\x01" { Ok(MemoryWrite({...access, data: head[40..40 + access.width]})) } else { Ok(MemoryRead(access)) }
    }
    8 => Ok(Shutdown)
    9 => Ok(Failed(f"entry failed: {head[32..40].hex()}"))
    17 => Ok(Failed(f"KVM internal error: {head[32..64].hex()}"))
    else => Ok(Failed(f"exit reason {reason}"))
  }
}

## Answers a port read.
export proc reply_port(vcpu: Vcpu, access: PortAccess, value: Bytes) -> Result[Unit, Error] {
  vcpu.page.write_at(access.data_at, value)
}

## Answers a memory read.
export proc reply_memory(vcpu: Vcpu, value: Bytes) -> Result[Unit, Error] {
  vcpu.page.write_at(40, value)
}

## Stops every processor with its I/O finished, so that its state is complete.
## Returns false when one has an exit that must be handled first.
export proc stop(vm: Vm) -> Result[Bool, Error] {
  var complete = true
  for vcpu in vm.vcpus {
    if linux.kvm_stop(vcpu.page)? { complete = false }
  }
  Ok(complete)
}

## Releases the VM. Closing a run page stops its processor. Every run page and
## descriptor is released; any failure is returned, the first as cause.
export proc destroy(vm: Vm) -> Result[Unit, Error] {
  var cleanup: List[Error] = []
  for vcpu in vm.vcpus {
    if let Err(problem) = vcpu.page.close() { cleanup += [problem] }
    if let Err(problem) = unix.close_fd(vcpu.exited) { cleanup += [problem] }
    if let Err(problem) = unix.close_fd(vcpu.fd) { cleanup += [problem] }
  }
  if let Err(problem) = unix.close_fd(vm.fd) { cleanup += [problem] }
  if let Err(problem) = unix.close_fd(vm.kvm) { cleanup += [problem] }
  if cleanup.is_empty() { return Ok(()) }
  if cleanup.len() == 1 { return Err(cleanup[0]) }
  Err(errors.VmmError.Host(errors.combined(cleanup[0], cleanup[1..])), cause: cleanup[0])
}
