##! Moves processor and platform state between KVM and the format's types. Every
##! processor must be stopped.

use contracts.errors
use host.kvm
use snapshot.state.format

const MAX_MSRS = 1024
const MAX_CPUID = 256
const CAP_XSAVE2 = 208

proc command(fd: Int, request: Int, value: Bytes) -> Result[Unit, Error] {
  let _ = linux.ioctl(fd, request, value, 0)?
  Ok(())
}

proc msr_indices(vm: kvm.Vm) -> Result[Bytes, Error] {
  let data = linux.ioctl(vm.kvm, linux.net_constants().KVM_GET_MSR_INDEX_LIST, bytes.pack_le(MAX_MSRS, 4)?, 4 + MAX_MSRS * 4)?
  let count = bytes.unpack_le(data, 4)?
  if count <= 0 or count > MAX_MSRS { return Err(errors.VmmError.Unsupported("MSR index count")) }
  Ok(data[4..4 + count * 4])
}

proc processor(vcpu: kvm.Vcpu, indices: Bytes) -> Result[format.Processor, Error] {
  let c = linux.net_constants()
  let entries = collect {
    for index in range(indices.len() / 4) {
      yield bytes.concat([indices[index * 4..index * 4 + 4], bytes.zero(12)?])
    }
  }
  let msrs = linux.ioctl(vcpu.fd, c.KVM_GET_MSRS, bytes.concat([bytes.pack_le(entries.len(), 4)?, bytes.zero(4)?, @entries]), 8 + entries.len() * 16)?
  let cpuid = linux.ioctl(vcpu.fd, c.KVM_GET_CPUID2, bytes.concat([bytes.pack_le(MAX_CPUID, 4)?, bytes.zero(4)?]), 8 + MAX_CPUID * 40)?
  let count = bytes.unpack_le(cpuid, 4)?
  if count > MAX_CPUID { return Err(errors.VmmError.Unsupported("CPUID count")) }
  Ok(format.Processor(
    id: vcpu.id, registers: kvm.registers(vcpu)?, special_registers: kvm.special_registers(vcpu)?,
    extended_state: linux.ioctl(vcpu.fd, c.KVM_GET_XSAVE, b"", 4096)?,
    extended_control: linux.ioctl(vcpu.fd, c.KVM_GET_XCRS, b"", 392)?,
    debug_registers: linux.ioctl(vcpu.fd, c.KVM_GET_DEBUGREGS, b"", 128)?, local_apic: kvm.local_apic(vcpu)?,
    events: linux.ioctl(vcpu.fd, c.KVM_GET_VCPU_EVENTS, b"", 64)?,
    run_state: linux.ioctl(vcpu.fd, c.KVM_GET_MP_STATE, b"", 4)?, features: cpuid[..8 + count * 40], msrs:,
    tsc_khz: bytes.unpack_le(linux.ioctl(vcpu.fd, c.KVM_GET_TSC_KHZ, b"", 4)?, 4)?,
  ))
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
  var chips: List[Bytes] = []
  for id in range(3) { chips += [linux.ioctl(vm.fd, c.KVM_GET_IRQCHIP, bytes.pack_le(id, 4)?, 520)?] }
  Ok(format.Platform(interrupt_chips: chips, timer: linux.ioctl(vm.fd, c.KVM_GET_PIT2, b"", 112)?, clock: linux.ioctl(vm.fd, c.KVM_GET_CLOCK, b"", 48)?))
}

## Refuses a state this host's processors or KVM cannot continue.
export proc require_compatible(vm: kvm.Vm, state: format.State) -> Result[Unit, Error] {
  format.require_layout(state)?
  require_xsave(vm)?
  if vm.vcpus.len() != state.processors.len() { return Err(errors.VmmError.Unsupported("processor count")) }
  let raw = kvm.supported_cpuid(vm)?
  let offered = bytes.concat([bytes.pack_le(raw.len() / 40, 4)?, bytes.zero(4)?, raw])
  let indices = msr_indices(vm)?
  var supported: Map[Int] = {}
  for at in range(indices.len() / 4) { supported[f"{bytes.unpack_le(indices, 4, offset: at * 4)?}"] = 1 }
  for item in state.processors {
    format.require_features(item.features, offered)?
    let count = bytes.unpack_le(item.msrs, 4)?
    if count <= 0 or count > MAX_MSRS { return Err(errors.VmmError.Invalid("MSR count")) }
    if count != supported.len() { return Err(errors.VmmError.Unsupported("incomplete MSR set")) }
    if item.tsc_khz <= 0 or item.tsc_khz > 4294967295 { return Err(errors.VmmError.Invalid("TSC frequency")) }
    var seen: Map[Int] = {}
    for index in range(count) {
      let at = 8 + index * 16
      let key = f"{bytes.unpack_le(item.msrs, 4, offset: at)?}"
      if key in seen { return Err(errors.VmmError.Invalid("duplicate MSR")) }
      if key not in supported { return Err(errors.VmmError.Unsupported("MSR index")) }
      seen[key] = 1
    }
  }
  Ok(())
}

## Writes the state into a VM that has the same number of processors.
export proc restore(vm: kvm.Vm, state: format.State) -> Result[Unit, Error] {
  require_compatible(vm, state)?
  let c = linux.net_constants()
  for id in range(3) {
    if bytes.unpack_le(state.platform.interrupt_chips[id], 4)? != id { return Err(errors.VmmError.Invalid("interrupt chip number")) }
    command(vm.fd, c.KVM_SET_IRQCHIP, state.platform.interrupt_chips[id])?
  }
  command(vm.fd, c.KVM_SET_PIT2, state.platform.timer)?
  let clock = state.platform.clock
  command(vm.fd, c.KVM_SET_CLOCK, bytes.concat([clock[..8], bytes.zero(4)?, clock[12..]]))?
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
    command(vcpu.fd, c.KVM_SET_MSRS, saved.msrs)?
    command(vcpu.fd, c.KVM_SET_VCPU_EVENTS, saved.events)?
  }
  Ok(())
}
