##! The versioned, checksummed encoding of a machine's state. Decoding refuses
##! anything it does not know completely.
##!
##! The file starts with MAGIC, the version as a little-endian u32 and four zero
##! bytes. The SHA-256 digest of the payload follows as 64 lowercase hexadecimal
##! digits, and then the payload, which ends with the file.

use contracts.errors
use contracts.machine

## The first bytes of a state file.
export const MAGIC = b"XVMMSTAT"

## The version this monitor writes and the only one it reads.
export const VERSION = 1

## One processor: each field is the kernel structure KVM returned.
export type Processor = {
  id: Int,
  registers: Bytes,
  special_registers: Bytes,
  extended_state: Bytes,
  extended_control: Bytes,
  debug_registers: Bytes,
  local_apic: Bytes,
  events: Bytes,
  run_state: Bytes,
  features: Bytes,
  msrs: Bytes,
  tsc_khz: Int,
}

## The interrupt controllers, the timer and the clock.
export type Platform = {interrupt_chips: List[Bytes], timer: Bytes, clock: Bytes}

## A device: its model's own encoding under its id.
export type Device = {id: Str, kind: Str, state: Bytes}

## Everything but RAM.
export type State = {machine: machine.Machine, processors: List[Processor], platform: Platform, devices: List[Device], memory_digest: Str?}

## Refuses with Unsupported a state whose structures are not the ones this
## monitor writes. In bytes: registers 144, special registers 312, extended
## state 4096, extended control 392, debug registers 128, local APIC 1024,
## events 64, run state 4, features 8 + 40 n and msrs 8 + 16 n for the count n
## they start with, three interrupt chips of 520 each, timer 112 and clock 48.
## The processors are numbered from 0 and as many as the machine has.
export pure require_layout(_state: State) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Refuses with Unsupported a processor another host cannot continue. Both are
## struct kvm_cpuid2. The vendor in leaf 0 must be equal, and offered must have
## every feature bit of saved in leaf 1 (ecx, edx), leaf 7 (ebx, ecx, edx) and
## leaf 0x80000001 (ecx, edx). OSXSAVE and OSPKE only repeat a control register
## and do not count.
export pure require_features(_saved: Bytes, _offered: Bytes) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Encodes a state.
export pure encode(_state: State) -> Result[Bytes, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Decodes a state. Truncated, altered or unknown input fails with Invalid,
## another version with Unsupported.
export pure decode(_data: Bytes) -> Result[State, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}
