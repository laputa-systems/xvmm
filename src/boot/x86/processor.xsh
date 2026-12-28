##! The state each processor starts in: features, registers and model-specific
##! registers of the PVH and the 64-bit Linux entry.

use contracts.errors
use contracts.layout
use contracts.wire
use host.kvm
use memory.guest

## How the first instruction runs. Pvh is flat 32-bit code with the start
## information in rbx; Linux is 64-bit code with the zero page in rsi.
export enum Entry { Pvh(Int), Linux(Int) }

const CPUID_ENTRY = 40
const FAST_STRINGS = 1
# CPUID leaf 0 reports the vendor AuthenticAMD (0x68747541, 0x444d4163, 0x69746e65).
const AMD_VENDOR_EBX = 1752462657
const AMD_VENDOR_ECX = 1145913699
const AMD_VENDOR_EDX = 1769238117
# CPUID.7.0:EDX bit 29 (0x20000000) enumerates the IA32_ARCH_CAPABILITIES MSR.
const ARCH_CAPABILITIES = 536870912
const MTRR_ENABLED_WRITE_BACK = 2054
const PRESENT_WRITABLE = 3
const LARGE_PAGE = 128

type Segment = {limit: Int, selector: Int, kind: Int, system: Int, wide: Int, long: Int}

const CODE_32 = Segment(limit: 4294967295, selector: 8, kind: 11, system: 1, wide: 1, long: 0)
const CODE_64 = Segment(limit: 4294967295, selector: 8, kind: 11, system: 1, wide: 0, long: 1)
const DATA = Segment(limit: 4294967295, selector: 16, kind: 3, system: 1, wide: 1, long: 0)
const TASK_32 = Segment(limit: 103, selector: 24, kind: 11, system: 0, wide: 0, long: 0)
const TASK_64 = Segment(limit: 4294967295, selector: 24, kind: 11, system: 0, wide: 0, long: 0)

pure segment(value: Segment) -> Result[Bytes] {
  let granular = if value.limit > 1048575 { 1 } else { 0 }
  Ok(bytes.concat([
    bytes.zero(8)?, bytes.pack_le(value.limit, 4)?, bytes.pack_le(value.selector, 2)?,
    bytes.from_ints([value.kind, 1, 0, value.wide, value.system, value.long, granular, 0, 0, 0])?,
  ]))
}

pure descriptor_table(entry: Entry) -> List[Int] {
  match entry {
    Pvh(_) => [0, 58435744481476610, 58426948388454400, 152832116260967]
    Linux(_) => [0, 49428545226735620, 58426948388454400, 40403753785950210]
  }
}

## Writes the descriptor tables, and the identity map of the first GiB for 64-bit entry.
export proc write_tables(ram: guest.Memory, entry: Entry) -> Result[Unit, Error] {
  guest.write(ram, layout.BOOT_GDT, bytes.concat([bytes.pack_le(value, 8)? for value in descriptor_table(entry)]))
  guest.write(ram, layout.BOOT_IDT, bytes.zero(8)?)
  if let Linux(_) = entry {
    let directory = layout.PAGE_TABLES + 4096
    let pages = directory + 4096
    guest.write(ram, layout.PAGE_TABLES, bytes.pack_le(directory + PRESENT_WRITABLE, 8)?)
    guest.write(ram, directory, bytes.pack_le(pages + PRESENT_WRITABLE, 8)?)
    guest.write(ram, pages, bytes.concat([bytes.pack_le(index * 2097152 + LARGE_PAGE + PRESENT_WRITABLE, 8)? for index in range(512)]))
  }
}

## struct kvm_sregs for the entry, from the values KVM starts with.
export pure special_registers(before: Bytes, entry: Entry) -> Result[Bytes, Error] {
  let long = match entry { Pvh(_) => false, Linux(_) => true }
  let data = segment(DATA)?
  let segments = bytes.concat([
    segment(if long { CODE_64 } else { CODE_32 })?, data, data, data, data, data, segment(if long { TASK_64 } else { TASK_32 })?,
  ])
  var after = wire.splice(before, 0, segments)?
  after = wire.put(after, 192, layout.BOOT_GDT, 8)?
  after = wire.put(after, 200, 31, 2)?
  after = wire.put(after, 208, layout.BOOT_IDT, 8)?
  after = wire.put(after, 216, 7, 2)?
  if !long { return Ok(wire.put(after, 224, 17, 8)?) }
  after = wire.put(after, 224, 2147483665, 8)?
  after = wire.put(after, 240, layout.PAGE_TABLES, 8)?
  after = wire.put(after, 248, 32, 8)?
  Ok(wire.put(after, 264, 1280, 8)?)
}

## struct kvm_regs for the entry.
export pure registers(entry: Entry, instruction: Int) -> Result[Bytes, Error] {
  let numbers = match entry {
    Pvh(info) => [0, info, 0, 0, 0, 0, 0, 0]
    Linux(page) => [0, 0, 0, 0, page, 0, layout.BOOT_STACK, layout.BOOT_STACK]
  }
  Ok(bytes.concat([@[bytes.pack_le(value, 8)? for value in numbers], bytes.zero(64)?, bytes.pack_le(instruction, 8)?, bytes.pack_le(2, 8)?]))
}

## The features KVM offers, with the identity of one of count processors. On an
## AMD host the IA32_ARCH_CAPABILITIES bit of CPUID.7.0:EDX (0x20000000) is
## cleared, as the reference's AMD CPUID normalization does: KVM sets the bit
## but the MSR is not available on AMD hardware.
export pure features(supported: Bytes, id: Int, count: Int) -> Result[Bytes, Error] {
  var amd = false
  for at in range(supported.len() / CPUID_ENTRY) {
    let entry = supported[at * CPUID_ENTRY..(at + 1) * CPUID_ENTRY]
    if bytes.unpack_le(entry, 4)? == 0 {
      amd = bytes.unpack_le(entry, 4, 16)? == AMD_VENDOR_EBX and bytes.unpack_le(entry, 4, 20)? == AMD_VENDOR_ECX and bytes.unpack_le(entry, 4, 24)? == AMD_VENDOR_EDX
      break
    }
  }
  let entries = collect {
    for index in range(supported.len() / CPUID_ENTRY) {
      let entry = supported[index * CPUID_ENTRY..(index + 1) * CPUID_ENTRY]
      let leaf = bytes.unpack_le(entry, 4)?
      if leaf == 1 {
        yield wire.splice(entry, 17, bytes.from_ints([8, count, id])?)?
      } else if leaf == 11 {
        yield wire.put(entry, 24, id, 4)?
      } else if leaf == 7 and bytes.unpack_le(entry, 4, 4)? == 0 and amd {
        yield wire.put(entry, 24, bytes.unpack_le(entry, 4, 24)?.clear_bits(ARCH_CAPABILITIES), 4)?
      } else {
        yield entry
      }
    }
  }
  Ok(bytes.concat(entries))
}

const BOOT_MSRS = [372, 373, 374, 3221225601, 3221225603, 3221225730, 3221225604, 3221225602, 16]

## Prepares every processor to enter the image at instruction. Only the first
## runs; the others wait for a startup interrupt.
export proc configure(vm: kvm.Vm, entry: Entry, instruction: Int) -> Result[Unit, Error] {
  let supported = kvm.supported_cpuid(vm)?
  let zero = bytes.zero(8)?
  let msrs = [
    @[kvm.Msr(index:, value: zero) for index in BOOT_MSRS],
    kvm.Msr(index: 416, value: bytes.pack_le(FAST_STRINGS, 8)?),
    kvm.Msr(index: 767, value: bytes.pack_le(MTRR_ENABLED_WRITE_BACK, 8)?),
  ]
  let floating_point = wire.put(wire.put(bytes.zero(416)?, 128, 895, 2)?, 408, 8064, 4)?
  for vcpu in vm.vcpus {
    kvm.set_cpuid(vcpu, features(supported, vcpu.id, vm.vcpus.len())?)
    kvm.set_msrs(vcpu, msrs)
    kvm.set_registers(vcpu, registers(entry, instruction)?)
    kvm.set_fpu(vcpu, floating_point)
    kvm.set_special_registers(vcpu, special_registers(kvm.special_registers(vcpu)?, entry)?)
    let apic = kvm.local_apic(vcpu)?
    let external = delivery(apic, 848, 7)?
    kvm.set_local_apic(vcpu, delivery(external, 864, 4)?)
  }
}

pure delivery(apic: Bytes, register: Int, mode: Int) -> Result[Bytes] {
  let value = bytes.unpack_le(apic, 4, offset: register)?
  wire.put(apic, register, value - value.bit_and(1792) + mode * 256, 4)
}
