##! Moves processor and platform state between KVM and the format's types. Every
##! processor must be stopped.

use contracts.errors
use host.kvm
use snapshot.state.format

const MAX_MSRS = 1024
const MAX_CPUID = 256
const CAP_XSAVE2 = 208
const DEADLINE = 1760
const CR0_OFFSET = 224
const CR4_OFFSET = 248
const CR4_CET = 8388608

proc command(fd: Int, request: Int, value: Bytes) -> Result[Unit, Error] {
  let _ = linux.ioctl(fd, request, value, 0)?
  Ok(())
}

# Firecracker v1.19 x86 serialization ranges exclude MCG_CTL, PMU, VMX and Hyper-V.
pure serializable(index: Int) -> Bool {
  index in [
    0, 1, 16, 23, 27, 42, 44, 52, 58, 59, 72, 73, 121, 139, 158,
    205, 206, 226, 231, 232, 254, 286, 290, 320, 372, 373, 374, 377, 378,
    408, 416, 420, 426, 429, 430, 452, 453, 473, 475, 476, 477, 478, 508,
    1020, 1021, 1022, 1542, 1546, 1547, 1548, 1552, 1553, 1555, 1556, 1560, 1561,
    1563, 1564, 1608, 1609, 1610, 1611, 1612, DEADLINE, 3488, 3221291029, 3221291295,
  ] or (index >= 512 and index < 768) or (index >= 1024 and index < 1152) or
    (index >= 2048 and index < 3072) or (index >= 1263947008 and index <= 1263947263) or
    (index >= 3221225600 and index <= 3221225604) or (index >= 3221225728 and index <= 3221225731)
}

pure require_shadow_stack_absent(features: Bytes, special: Bytes) -> Result[Unit, Error] {
  let cr0 = bytes.unpack_le(special, 8, offset: CR0_OFFSET)?
  let cr4 = bytes.unpack_le(special, 8, offset: CR4_OFFSET)?
  if cr0 < 0 or cr0 > 4294967295 or cr4 < 0 or cr4 > 4294967295 {
    return Err(errors.VmmError.Invalid("reserved control register bits"))
  }
  if cr4.bit_and(CR4_CET) == 0 { return Ok(()) }
  for i in range((features.len() - 8) / 40) {
    let at = 8 + i * 40
    if bytes.unpack_le(features, 4, offset: at)? == 7 and bytes.unpack_le(features, 4, offset: at + 4)? == 0 and
      bytes.unpack_le(features, 4, offset: at + 20)?.bit_and(128) != 0 {
      return Err(errors.VmmError.Unsupported("guest shadow stack pointer"))
    }
  }
  Ok(())
}

proc msr_indices(vm: kvm.Vm) -> Result[List[Int], Error] {
  let data = linux.ioctl(vm.kvm, linux.net_constants().KVM_GET_MSR_INDEX_LIST, bytes.pack_le(MAX_MSRS, 4)?, 4 + MAX_MSRS * 4)?
  let count = bytes.unpack_le(data, 4)?
  if count <= 0 or count > MAX_MSRS { return Err(errors.VmmError.Unsupported("MSR index count")) }
  let indices = [bytes.unpack_le(data, 4, offset: 4 + i * 4)? for i in range(count)]
  Ok([index for index in indices if serializable(index)])
}

# KVM may clear a deadline before the interrupt reaches the guest.
pure repair_deadline(indices: List[Int], rows: Bytes) -> Result[Bytes, Error] {
  var tsc = b""
  var deadline = 0
  for i in range(indices.len()) {
    let at = 16 + 16 * i
    if indices[i] == 16 { tsc = rows[at..at + 8] }
    if indices[i] == DEADLINE { deadline = at }
  }
  if deadline == 0 or tsc.is_empty() or rows[deadline..deadline + 8] != bytes.zero(8)? { return Ok(rows) }
  Ok(bytes.concat([rows[..deadline], tsc, rows[deadline + 8..]]))
}

proc processor(vcpu: kvm.Vcpu, indices: List[Int]) -> Result[format.Processor, Error] {
  let c = linux.net_constants()
  # GET_MP_STATE may accept APIC events and change the registers being captured.
  let run_state = linux.ioctl(vcpu.fd, c.KVM_GET_MP_STATE, b"", 4)?
  let registers = kvm.registers(vcpu)?
  let special_registers = kvm.special_registers(vcpu)?
  let extended_state = linux.ioctl(vcpu.fd, c.KVM_GET_XSAVE, b"", 4096)?
  let extended_control = linux.ioctl(vcpu.fd, c.KVM_GET_XCRS, b"", 392)?
  let debug_registers = linux.ioctl(vcpu.fd, c.KVM_GET_DEBUGREGS, b"", 128)?
  let local_apic = kvm.local_apic(vcpu)?
  let tsc_khz = bytes.unpack_le(linux.ioctl(vcpu.fd, c.KVM_GET_TSC_KHZ, b"", 4)?, 4)?
  let cpuid = linux.ioctl(vcpu.fd, c.KVM_GET_CPUID2, bytes.pack_le(MAX_CPUID, 4)?, 8 + MAX_CPUID * 40)?
  let count = bytes.unpack_le(cpuid, 4)?
  if count > MAX_CPUID { return Err(errors.VmmError.Unsupported("CPUID count")) }
  let features = cpuid[..8 + count * 40]
  require_shadow_stack_absent(features, special_registers)?
  let entries = [bytes.concat([bytes.pack_le(index, 4)?, bytes.zero(12)?]) for index in indices]
  let rows = linux.ioctl(vcpu.fd, c.KVM_GET_MSRS, bytes.concat([bytes.pack_le(entries.len(), 4)?, bytes.zero(4)?, @entries]), 8 + entries.len() * 16)?
  let msrs = repair_deadline(indices, rows)?
  let events = linux.ioctl(vcpu.fd, c.KVM_GET_VCPU_EVENTS, b"", 64)?
  Ok(format.Processor(id: vcpu.id, registers:, special_registers:, extended_state:, extended_control:, debug_registers:,
    local_apic:, events:, run_state:, features:, msrs:, tsc_khz:))
}

proc require_xsave(vm: kvm.Vm) -> Result[Unit, Error] {
  let size = bytes.unpack_le(linux.ioctl(vm.fd, linux.net_constants().KVM_CHECK_EXTENSION, bytes.pack_le(CAP_XSAVE2, 4)?, 4)?, 4)?
  if size != 0 and size != 4096 { return Err(errors.VmmError.Unsupported("extended state size")) }
  Ok(())
}

## Reads every processor.
export proc processors(vm: kvm.Vm) -> Result[List[format.Processor], Error] {
  require_xsave(vm)?
  let indices = msr_indices(vm)?
  var found: List[format.Processor] = []
  for vcpu in vm.vcpus { found += [processor(vcpu, indices)?] }
  Ok(found)
}

## Reads the interrupt controllers, the timer and the clock.
export proc platform(vm: kvm.Vm) -> Result[format.Platform, Error] {
  let c = linux.net_constants()
  let timer = linux.ioctl(vm.fd, c.KVM_GET_PIT2, b"", 112)?
  let clock = linux.ioctl(vm.fd, c.KVM_GET_CLOCK, b"", 48)?
  var chips: List[Bytes] = []
  for id in range(3) { chips += [linux.ioctl(vm.fd, c.KVM_GET_IRQCHIP, bytes.pack_le(id, 4)?, 520)?] }
  Ok(format.Platform(interrupt_chips: chips, timer:, clock:))
}

## Refuses a state this host's processors or KVM cannot continue.
export proc require_compatible(vm: kvm.Vm, state: format.State) -> Result[Unit, Error] {
  format.require_layout(state)?
  require_xsave(vm)?
  if vm.vcpus.len() != state.processors.len() { return Err(errors.VmmError.Unsupported("processor count")) }
  for id in range(3) {
    if bytes.unpack_le(state.platform.interrupt_chips[id], 4)? != id { return Err(errors.VmmError.Invalid("interrupt chip number")) }
  }
  let raw = kvm.supported_cpuid(vm)?
  let offered = bytes.concat([bytes.pack_le(raw.len() / 40, 4)?, bytes.zero(4)?, raw])
  let indices = msr_indices(vm)?
  for item in state.processors {
    require_shadow_stack_absent(item.features, item.special_registers)?
    format.require_features(item.features, offered)?
    let count = bytes.unpack_le(item.msrs, 4)?
    if count <= 0 or count > MAX_MSRS { return Err(errors.VmmError.Invalid("MSR count")) }
    if count != indices.len() { return Err(errors.VmmError.Unsupported("incomplete MSR set")) }
    if item.tsc_khz <= 0 or item.tsc_khz > 4294967295 { return Err(errors.VmmError.Invalid("TSC frequency")) }
    for index in range(count) {
      if bytes.unpack_le(item.msrs, 4, offset: 8 + index * 16)? != indices[index] {
        return Err(errors.VmmError.Unsupported("MSR index order"))
      }
    }
  }
  Ok(())
}

## Writes the state into a VM that has the same number of processors.
export proc restore(vm: kvm.Vm, state: format.State) -> Result[Unit, Error] {
  require_compatible(vm, state)?
  let c = linux.net_constants()
  command(vm.fd, c.KVM_SET_PIT2, state.platform.timer)?
  let clock = state.platform.clock
  command(vm.fd, c.KVM_SET_CLOCK, bytes.concat([clock[..8], bytes.zero(4)?, clock[12..]]))?
  for id in range(3) {
    command(vm.fd, c.KVM_SET_IRQCHIP, state.platform.interrupt_chips[id])?
  }
  var deadlines: List[Bytes] = []
  for id in range(vm.vcpus.len()) {
    let vcpu = vm.vcpus[id]
    let saved = state.processors[id]
    kvm.set_cpuid(vcpu, saved.features[8..])?
    command(vcpu.fd, c.KVM_SET_TSC_KHZ, bytes.pack_le(saved.tsc_khz, 4)?)?
    command(vcpu.fd, c.KVM_SET_MP_STATE, saved.run_state)?
    kvm.set_registers(vcpu, saved.registers)?
    kvm.set_special_registers(vcpu, saved.special_registers)?
    command(vcpu.fd, c.KVM_SET_XSAVE, saved.extended_state)?
    command(vcpu.fd, c.KVM_SET_XCRS, saved.extended_control)?
    command(vcpu.fd, c.KVM_SET_DEBUGREGS, saved.debug_registers)?
    kvm.set_local_apic(vcpu, saved.local_apic)?
    var deadline = b""
    var ordinary: List[kvm.Msr] = []
    for i in range(bytes.unpack_le(saved.msrs, 4)?) {
      let at = 8 + i * 16
      let index = bytes.unpack_le(saved.msrs, 4, offset: at)?
      let value = saved.msrs[at + 8..at + 16]
      if index == DEADLINE { deadline = value } else { ordinary += [kvm.Msr(index:, value:)] }
    }
    deadlines += [deadline]
    kvm.set_msrs(vcpu, ordinary)?
    command(vcpu.fd, c.KVM_SET_VCPU_EVENTS, saved.events)?
  }
  # KVM must see the restored TSC before an armed TSC deadline.
  for id in range(deadlines.len()) {
    if !deadlines[id].is_empty() and deadlines[id] != bytes.zero(8)? {
      kvm.set_msrs(vm.vcpus[id], [kvm.Msr(index: DEADLINE, value: deadlines[id])])?
    }
  }
  Ok(())
}
