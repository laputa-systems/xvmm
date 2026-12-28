use host.kvm

const CAP_XSAVE2 = 208

let vm = kvm.add_vcpu(kvm.create()?)?
defer kvm.destroy(vm)?
let other = kvm.add_vcpu(kvm.create()?)?
defer kvm.destroy(other)?
let source = vm.vcpus[0]
let target = other.vcpus[0]
let c = linux.net_constants()
let size = bytes.unpack_le(linux.ioctl(vm.fd, c.KVM_CHECK_EXTENSION, bytes.pack_le(CAP_XSAVE2, 4)?, 4)?, 4)?
assert size == 0 or size == 4096
kvm.set_cpuid(source, kvm.supported_cpuid(vm)?)?
let cpuid = linux.ioctl(source.fd, c.KVM_GET_CPUID2, bytes.concat([bytes.pack_le(256, 4)?, bytes.zero(4)?]), 10248)?
let leaves = bytes.unpack_le(cpuid, 4)?
assert leaves > 0 and leaves <= 256
let nonce = random.secure_bytes(8)?
let regs = kvm.registers(source)?
kvm.set_registers(source, bytes.concat([nonce, regs[8..]]))?
let msrs = linux.ioctl(vm.kvm, c.KVM_GET_MSR_INDEX_LIST, bytes.pack_le(1024, 4)?, 4100)?
let count = bytes.unpack_le(msrs, 4)?
assert count > 0 and count <= 1024
let entries = collect {
  for i in range(count) {
    let off = 4 + i * 4
    yield bytes.concat([msrs[off..off + 4], bytes.zero(12)?])
  }
}
let rows = linux.ioctl(source.fd, c.KVM_GET_MSRS, bytes.concat([bytes.pack_le(count, 4)?, bytes.zero(4)?, @entries]), 8 + count * 16)?
assert bytes.unpack_le(rows, 4)? == count
let timer = linux.ioctl(vm.fd, c.KVM_GET_PIT2, b"", 112)?
let clock = linux.ioctl(vm.fd, c.KVM_GET_CLOCK, b"", 48)?
let _ = linux.ioctl(other.fd, c.KVM_SET_PIT2, timer, 0)?
let _ = linux.ioctl(other.fd, c.KVM_SET_CLOCK, bytes.concat([clock[..8], bytes.zero(4)?, clock[12..]]), 0)?
for chip in range(3) {
  let state = linux.ioctl(vm.fd, c.KVM_GET_IRQCHIP, bytes.pack_le(chip, 4)?, 520)?
  assert bytes.unpack_le(state, 4)? == chip
  let _ = linux.ioctl(other.fd, c.KVM_SET_IRQCHIP, state, 0)?
}
kvm.set_cpuid(target, cpuid[8..8 + leaves * 40])?
let _ = linux.ioctl(target.fd, c.KVM_SET_MP_STATE, linux.ioctl(source.fd, c.KVM_GET_MP_STATE, b"", 4)?, 0)?
kvm.set_registers(target, kvm.registers(source)?)?
kvm.set_special_registers(target, kvm.special_registers(source)?)?
let _ = linux.ioctl(target.fd, c.KVM_SET_XSAVE, linux.ioctl(source.fd, c.KVM_GET_XSAVE, b"", 4096)?, 0)?
let _ = linux.ioctl(target.fd, c.KVM_SET_XCRS, linux.ioctl(source.fd, c.KVM_GET_XCRS, b"", 392)?, 0)?
let _ = linux.ioctl(target.fd, c.KVM_SET_DEBUGREGS, linux.ioctl(source.fd, c.KVM_GET_DEBUGREGS, b"", 128)?, 0)?
kvm.set_local_apic(target, kvm.local_apic(source)?)?
let _ = linux.ioctl(target.fd, c.KVM_SET_MSRS, rows, 0)?
let _ = linux.ioctl(target.fd, c.KVM_SET_VCPU_EVENTS, linux.ioctl(source.fd, c.KVM_GET_VCPU_EVENTS, b"", 64)?, 0)?
assert kvm.registers(target)?[..8] == nonce
assert kvm.set_registers(target, regs[..143]) is Err(_)
assert kvm.set_registers(target, bytes.zero(145)?) is Err(_)
assert kvm.set_special_registers(target, bytes.zero(311)?) is Err(_)
assert kvm.set_local_apic(target, bytes.zero(1023)?) is Err(_)
assert kvm.set_fpu(target, bytes.zero(415)?) is Err(_)
assert kvm.set_cpuid(target, bytes.zero(39)?) is Err(_)
assert kvm.set_msrs(target, [kvm.Msr(index: 16, value: bytes.zero(7)?)]) is Err(_)
assert kvm.registers(target)?[..8] == nonce
print f"stopped VM state transfer passed with {count} MSRs and {leaves} CPUID entries"
