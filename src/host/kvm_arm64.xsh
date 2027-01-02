##! The arm64 side of the Linux KVM boundary: the structures the arm64 ioctls
##! take and return, the identifier of each register the board writes with
##! ONE_REG, the capability check, and the exit a processor leaves on its run
##! page. The VM, memory slot and run page operations are host.kvm's: their
##! numbers and layouts are the same on arm64. The requests that carry a host
##! pointer (KVM_GET_ONE_REG, KVM_SET_ONE_REG and a device attribute with an
##! address) wait for dedicated runtime operations; docs/arm64-kvm.md lists them.

use contracts.errors

const API_VERSION = 12
const PAGE = 4096

# KVM_EXIT_* reasons an arm64 run page carries.
const EXIT_MMIO = 6
const EXIT_SHUTDOWN = 8
const EXIT_FAIL_ENTRY = 9
const EXIT_INTERNAL_ERROR = 17
const EXIT_SYSTEM_EVENT = 24
const EXIT_ARM_NISV = 28

# KVM_SYSTEM_EVENT_* types. PSCI SYSTEM_OFF and SYSTEM_RESET arrive as these.
const SYSTEM_EVENT_SHUTDOWN = 1
const SYSTEM_EVENT_RESET = 2

# Register identifier fields: KVM_REG_ARM64 | KVM_REG_SIZE_U64 | coproc.
const CORE_BASE = 6931039826524241920
const SYSREG_BASE = 6931039826524438528

## KVM capability numbers the board queries on /dev/kvm.
export const CAP_USER_MEMORY = 3
## KVM_CAP_ONE_REG.
export const CAP_ONE_REG = 70
## KVM_CAP_DEVICE_CTRL.
export const CAP_DEVICE_CTRL = 89
## KVM_CAP_ARM_PSCI_0_2.
export const CAP_ARM_PSCI_0_2 = 102
## KVM_CAP_IMMEDIATE_EXIT.
export const CAP_IMMEDIATE_EXIT = 136
## KVM_CAP_ARM_VM_IPA_SIZE: the number of guest-physical address bits.
export const CAP_ARM_VM_IPA_SIZE = 165

## KVM_ARM_VCPU_PSCI_0_2, a feature bit of kvm_vcpu_init.
export const FEATURE_PSCI_0_2 = 2

## KVM_DEV_TYPE_ARM_VGIC_V3, the device KVM_CREATE_DEVICE takes.
export const DEVICE_VGIC_V3 = 7
## KVM_DEV_ARM_VGIC_GRP_ADDR, the attribute group of the GICv3 addresses.
export const VGIC_GROUP_ADDR = 0
## KVM_VGIC_V3_ADDR_TYPE_DIST, the distributor address attribute.
export const VGIC_ADDR_DIST = 2
## KVM_VGIC_V3_ADDR_TYPE_REDIST, the redistributor region address attribute.
export const VGIC_ADDR_REDIST = 3
## KVM_DEV_ARM_VGIC_GRP_CTRL, the attribute group of the VGIC control attribute.
export const VGIC_GROUP_CTRL = 4
## KVM_DEV_ARM_VGIC_CTRL_INIT, the attribute that finishes GICv3 setup.
export const VGIC_CTRL_INIT = 0

## The ONE_REG identifier of general register X0 (0x6030000000100000).
export const X0 = 6931039826524241920
## The ONE_REG identifier of the program counter (0x6030000000100040).
export const PC = 6931039826524241984
## The ONE_REG identifier of PSTATE (0x6030000000100042).
export const PSTATE = 6931039826524241986
## The ONE_REG identifier of SP_EL1 (0x6030000000100044).
export const SP_EL1 = 6931039826524241988
## The ONE_REG identifier of ELR_EL1 (0x6030000000100046).
export const ELR_EL1 = 6931039826524241990

## The ONE_REG identifier of MPIDR_EL1 (3, 0, 0, 0, 5).
export const MPIDR_EL1 = 6931039826524487685
## The ONE_REG identifier of SCTLR_EL1 (3, 0, 1, 0, 0).
export const SCTLR_EL1 = 6931039826524487808
## The ONE_REG identifier of TPIDR_EL1 (3, 0, 13, 0, 4).
export const TPIDR_EL1 = 6931039826524489348
## The ONE_REG identifier of MIDR_EL1 (3, 0, 0, 0, 0).
export const MIDR_EL1 = 6931039826524487680
## The ONE_REG identifier of ID_AA64MMFR4_EL1 (3, 0, 0, 7, 4).
export const ID_AA64MMFR4_EL1 = 6931039826524487740
## The ONE_REG identifier of CNTFRQ_EL0 (3, 3, 14, 0, 0).
export const CNTFRQ_EL0 = 6931039826524495616
## The ONE_REG identifier of CNTVCT_EL0 (3, 3, 14, 0, 2).
export const CNTVCT_EL0 = 6931039826524495618
## The ONE_REG identifier of CNTV_TVAL_EL0 (3, 3, 14, 3, 0).
export const CNTV_TVAL_EL0 = 6931039826524495640
## The ONE_REG identifier of CNTV_CTL_EL0 (3, 3, 14, 3, 1).
export const CNTV_CTL_EL0 = 6931039826524495641
## The ONE_REG identifier of CNTV_CVAL_EL0 (3, 3, 14, 3, 2).
export const CNTV_CVAL_EL0 = 6931039826524495642

## An access to an address outside guest memory (KVM_EXIT_MMIO). width is the
## access size in bytes and data the bytes a write carries.
export type MemoryAccess = {address: Int, width: Int, data: Bytes = b""}

## Why a processor stopped.
export enum Exit {
  MemoryRead(MemoryAccess),
  MemoryWrite(MemoryAccess),
  Shutdown,
  Failed(Str),
}

## The ONE_REG identifier of general register X<index>, 0 to 30. The core
## registers are the 4-byte slots of struct kvm_regs: 8 bytes each, so X<index>
## is slot 2*index.
export pure x_register(index: Int) -> Result[Int, Error] {
  return Err(errors.VmmError.Invalid(f"general register X{index}")) if index < 0 or index > 30
  Ok(CORE_BASE + index * 2)
}

## The ONE_REG identifier of the system register encoded by (op0, op1, CRn, CRm,
## op2), which are the fields of its AArch64 encoding.
export pure sysreg(op0: Int, op1: Int, crn: Int, crm: Int, op2: Int) -> Result[Int, Error] {
  if op0 < 0 or op0 > 3 or op1 < 0 or op1 > 7 or crn < 0 or crn > 15 or crm < 0 or crm > 15 or op2 < 0 or op2 > 7 {
    return Err(errors.VmmError.Invalid(f"system register ({op0}, {op1}, {crn}, {crm}, {op2})"))
  }
  Ok(SYSREG_BASE + op0 * 16384 + op1 * 2048 + crn * 128 + crm * 8 + op2)
}

## The 32-byte kvm_vcpu_init that KVM_ARM_VCPU_INIT takes: target and the
## feature numbers set in features[0], such as FEATURE_PSCI_0_2.
export pure vcpu_init(target: Int, features: List[Int]) -> Result[Bytes, Error] {
  return Err(errors.VmmError.Invalid(f"KVM target {target}")) if target < 0 or target > 4294967295
  var word = 0
  for feature in features {
    return Err(errors.VmmError.Invalid(f"KVM vCPU feature {feature}")) if feature < 0 or feature > 31
    word = word.bit_or(1.word_shl(feature))
  }
  Ok(bytes.concat([bytes.pack_le(target, 4)?, bytes.pack_le(word, 4)?, bytes.zero(24)?]))
}

## The target in the 32-byte kvm_vcpu_init reply of KVM_ARM_PREFERRED_TARGET.
export pure preferred_target(reply: Bytes) -> Result[Int, Error] {
  return Err(errors.VmmError.Invalid("preferred target reply")) if reply.len() != 32
  Ok(bytes.unpack_le(reply, 4, offset: 0)?)
}

## The 12-byte kvm_create_device that KVM_CREATE_DEVICE takes. The kernel
## writes the device descriptor into the reply at offset 4.
export pure create_device(device: Int) -> Result[Bytes, Error] {
  return Err(errors.VmmError.Invalid(f"KVM device type {device}")) if device < 0 or device > 4294967295
  Ok(bytes.concat([bytes.pack_le(device, 4)?, bytes.zero(8)?]))
}

## The device descriptor in the 12-byte reply of KVM_CREATE_DEVICE.
export pure created_device(reply: Bytes) -> Result[Int, Error] {
  return Err(errors.VmmError.Invalid("create device reply")) if reply.len() != 12
  Ok(bytes.unpack_le(reply, 4, offset: 4)?)
}

## Refuses a KVM without the interface this monitor is written against.
## ipa_bits is the value of KVM_CAP_ARM_VM_IPA_SIZE; the board's RAM lies below
## 4 GiB, which needs at least 32 bits of guest-physical address space.
export pure require_interface(
  version: Int, user_memory: Int, device_ctrl: Int, one_reg: Int, psci: Int,
  immediate_exit: Int, ipa_bits: Int, page_length: Int,
) -> Result[Unit, Error] {
  return Err(errors.VmmError.Unsupported(f"KVM API version {version}")) unless version == API_VERSION
  return Err(errors.VmmError.Unsupported("KVM lacks user memory regions")) unless user_memory > 0
  return Err(errors.VmmError.Unsupported("KVM lacks device control")) unless device_ctrl > 0
  return Err(errors.VmmError.Unsupported("KVM lacks one-register access")) unless one_reg > 0
  return Err(errors.VmmError.Unsupported("KVM lacks PSCI 0.2")) unless psci > 0
  return Err(errors.VmmError.Unsupported("KVM lacks immediate exit")) unless immediate_exit > 0
  return Err(errors.VmmError.Unsupported(f"KVM IPA space of {ipa_bits} bits")) unless ipa_bits >= 32
  return Err(errors.VmmError.Unsupported(f"vCPU page of {page_length} bytes")) unless page_length >= PAGE and page_length % PAGE == 0
  Ok(())
}

## Decodes the exit a processor left in its run page: the reason at offset 8,
## and the payload of KVM_EXIT_MMIO (address, data and size) or
## KVM_EXIT_SYSTEM_EVENT (type). PSCI SYSTEM_OFF and SYSTEM_RESET end the
## machine; every other system event, an unhandled MMIO instruction and an
## unknown reason are failures.
export proc decode(page: SharedMap) -> Result[Exit, Error] {
  let head = page.read_at(0, 64)?
  let reason = bytes.unpack_le(head, 4, offset: 8)?
  if reason == EXIT_MMIO {
    let address = bytes.unpack_le(head, 8, offset: 32)?
    let width = bytes.unpack_le(head, 4, offset: 48)?
    if width < 1 or width > 8 {
      return Err(errors.VmmError.Host(f"memory access of {width} bytes at {address}"))
    }
    let access = MemoryAccess(address: address, width: width)
    if head[52..53] == b"\x01" {
      return Ok(MemoryWrite({...access, data: head[40..40 + width]}))
    }
    return Ok(MemoryRead(access))
  }
  if reason == EXIT_SYSTEM_EVENT {
    let kind = bytes.unpack_le(head, 4, offset: 32)?
    if kind == SYSTEM_EVENT_SHUTDOWN or kind == SYSTEM_EVENT_RESET { return Ok(Shutdown) }
    return Ok(Failed(f"system event {kind}"))
  }
  if reason == EXIT_SHUTDOWN { return Ok(Shutdown) }
  if reason == EXIT_FAIL_ENTRY { return Ok(Failed(f"entry failed: {head[32..40].hex()}")) }
  if reason == EXIT_INTERNAL_ERROR { return Ok(Failed(f"KVM internal error: {head[32..64].hex()}")) }
  if reason == EXIT_ARM_NISV {
    return Ok(Failed(f"unhandled guest access: esr {head[32..40].hex()} ipa {head[40..48].hex()}"))
  }
  Ok(Failed(f"exit reason {reason}"))
}
