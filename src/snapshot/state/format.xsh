##! The versioned, checksummed encoding of a machine's state. Decoding refuses
##! anything it does not know completely.
##!
##! The file starts with MAGIC, the version as a little-endian u32 and four zero
##! bytes. The SHA-256 digest of the payload follows as 64 lowercase hexadecimal
##! digits, and then the payload, which ends with the file.

use contracts.errors
use contracts.layout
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

## Distinguish an unknown model version from a misplaced or malformed record.
export pure require_record(record: Device, id: Str, kind: Str) -> Result[Unit, Error] {
  let invalid = errors.VmmError.Invalid("snapshot device record")
  if record.id != id { return Err(invalid) }
  if record.kind == kind { return Ok(()) }
  let prefix = kind.split("-v")[0] + "-v"
  if !record.kind.starts_with(prefix) or !rx"^(0|[1-9][0-9]*)$".matches(record.kind[prefix.count_chars()..]) { return Err(invalid) }
  Err(errors.VmmError.Unsupported("snapshot device version"))
}

## Everything but RAM.
export type State = {machine: machine.Machine, processors: List[Processor], platform: Platform, devices: List[Device], memory_digest: Str?}

const HEADER = 80
const ENTRY = 40
const EBX = 1
const ECX = 2
const EDX = 3
const OSXSAVE = 134217728
const OSPKE = 16
const EXTENDED_LEAF = 2147483649
# Encoded-state bounds: the largest image decode admits, the longest list of
# each kind, the scalar limits the API also enforces, and the smallest encoding
# of one element, used to reject an impossible count before allocating it.
## Maximum complete encoded state, including its header.
export const MAX_STATE_BYTES = 16777216
const MAX_PROCESSORS = machine.MAX_VCPUS
const MAX_CHIPS = 3
const MAX_DRIVES = 19
const MAX_INTERFACES = 19
const MAX_DEVICES = 1024
const MAX_CPUID_ENTRIES = 256
const MAX_MEMORY_MIB = 1048576
const MAX_PATH_BYTES = 4096
const DRIVE_BYTES = 12
const INTERFACE_BYTES = 9
const PROCESSOR_BYTES = 56
const CHIP_BYTES = 4
const DEVICE_BYTES = 12

type BytesTaken = {value: Bytes, at: Int}
type TextTaken = {value: Str, at: Int}
type PathTaken = {value: Path, at: Int}
type IntTaken = {value: Int, at: Int}
type BoolTaken = {value: Bool, at: Int}
type BytesOptionTaken = {value: Bytes?, at: Int}
type TextOptionTaken = {value: Str?, at: Int}
type PathOptionTaken = {value: Path?, at: Int}
type BootOptionTaken = {value: machine.BootSource?, at: Int}
type VsockOptionTaken = {value: machine.Vsock?, at: Int}
type DriveTaken = {value: machine.Drive, at: Int}
type InterfaceTaken = {value: machine.NetworkInterface, at: Int}
type MachineTaken = {value: machine.Machine, at: Int}
type ProcessorTaken = {value: Processor, at: Int}
type PlatformTaken = {value: Platform, at: Int}
type DeviceTaken = {value: Device, at: Int}
type Spent = {data: Bytes, left: Int}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"state: {reason}") }

pure unsupported(reason: Str) -> Error { errors.VmmError.Unsupported(f"state: {reason}") }

pure pack_u32(value: Int) -> Result[Bytes, Error] {
  return Err(invalid("field is too long")) if value < 0 or value > 4294967295
  match bytes.pack_le(value, 4) {
    Ok(encoded) => Ok(encoded)
    else => Err(invalid("field is too long"))
  }
}

pure pack_i64(value: Int) -> Result[Bytes, Error] {
  match bytes.pack_signed(value, 8, "little") {
    Ok(encoded) => Ok(encoded)
    else => Err(invalid("integer cannot be encoded"))
  }
}

pure bool_field(value: Bool) -> Bytes { if value { b"\x01" } else { b"\x00" } }

# Subtracts the bytes a field needs from the remaining budget of its image.
pure spend(left: Int, count: Int) -> Result[Int, Error] {
  if count < 0 or count > left { return Err(invalid("too large")) }
  Ok(left - count)
}

pure bytes_field(value: Bytes, left: Int) -> Result[Spent, Error] {
  let rest = spend(left, 4 + value.len())?
  Ok(Spent(data: bytes.concat([pack_u32(value.len())?, value]), left: rest))
}

pure text_field(value: Str, left: Int) -> Result[Spent, Error] {
  let length = value.byte_len()
  let rest = spend(left, 4 + length)?
  Ok(Spent(data: bytes.concat([pack_u32(length)?, bytes.from_text(value)]), left: rest))
}

# The pinned runtime exposes a path's raw bytes only by converting them to
# bytes, which can copy before spend; decoded paths are bounded to MAX_PATH_BYTES.
pure path_field(value: Path, left: Int) -> Result[Spent, Error] {
  let raw = value.bytes()
  let rest = spend(left, 4 + raw.len())?
  Ok(Spent(data: bytes.concat([pack_u32(raw.len())?, raw]), left: rest))
}

pure optional_bytes(value: Bytes?, left: Int) -> Result[Spent, Error] {
  if let some = value {
    let rest = spend(left, 5 + some.len())?
    Ok(Spent(data: bytes.concat([b"\x01", pack_u32(some.len())?, some]), left: rest))
  } else {
    Ok(Spent(data: b"\x00", left: spend(left, 1)?))
  }
}

pure optional_text(value: Str?, left: Int) -> Result[Spent, Error] {
  if let some = value {
    let length = some.byte_len()
    let rest = spend(left, 5 + length)?
    Ok(Spent(data: bytes.concat([b"\x01", pack_u32(length)?, bytes.from_text(some)]), left: rest))
  } else {
    Ok(Spent(data: b"\x00", left: spend(left, 1)?))
  }
}

pure optional_path(value: Path?, left: Int) -> Result[Spent, Error] {
  if let some = value {
    let raw = some.bytes()
    let rest = spend(left, 5 + raw.len())?
    Ok(Spent(data: bytes.concat([b"\x01", pack_u32(raw.len())?, raw]), left: rest))
  } else {
    Ok(Spent(data: b"\x00", left: spend(left, 1)?))
  }
}

pure boot_field(value: machine.BootSource?, left: Int) -> Result[Spent, Error] {
  if let boot = value {
    let tag = spend(left, 1)?
    let kernel = path_field(boot.kernel, tag)?
    let initrd = optional_path(boot.initrd, kernel.left)?
    let arguments = text_field(boot.arguments, initrd.left)?
    Ok(Spent(data: bytes.concat([b"\x01", kernel.data, initrd.data, arguments.data]), left: arguments.left))
  } else {
    Ok(Spent(data: b"\x00", left: spend(left, 1)?))
  }
}

pure vsock_field(value: machine.Vsock?, left: Int) -> Result[Spent, Error] {
  if let some = value {
    let head = spend(left, 9)?
    let path = path_field(some.path, head)?
    Ok(Spent(data: bytes.concat([b"\x01", pack_i64(some.guest_cid)?, path.data]), left: path.left))
  } else {
    Ok(Spent(data: b"\x00", left: spend(left, 1)?))
  }
}

pure drive_field(drive: machine.Drive, left: Int) -> Result[Spent, Error] {
  let id = text_field(drive.id, left)?
  let root = spend(id.left, 1)?
  let read_only = spend(root, 1)?
  let path = path_field(drive.path, read_only)?
  let partuuid = optional_text(drive.partuuid, path.left)?
  let writeback = spend(partuuid.left, 1)?
  Ok(Spent(data: bytes.concat([
    id.data, path.data, bool_field(drive.root), bool_field(drive.read_only), partuuid.data, bool_field(drive.writeback),
  ]), left: writeback))
}

pure interface_field(item: machine.NetworkInterface, left: Int) -> Result[Spent, Error] {
  let id = text_field(item.id, left)?
  let tap = text_field(item.tap, id.left)?
  let mac = optional_bytes(item.mac, tap.left)?
  Ok(Spent(data: bytes.concat([id.data, tap.data, mac.data]), left: mac.left))
}

pure machine_field(value: machine.Machine, left: Int) -> Result[Spent, Error] {
  let head = spend(left, 18)?
  let boot = boot_field(value.boot, head)?
  let drives = spend(boot.left, 4)?
  var drive_parts: List[Bytes] = []
  var cursor = drives
  for item in value.drives {
    let one = drive_field(item, cursor)?
    drive_parts += [one.data]
    cursor = one.left
  }
  let interfaces = spend(cursor, 4)?
  var interface_parts: List[Bytes] = []
  cursor = interfaces
  for item in value.interfaces {
    let one = interface_field(item, cursor)?
    interface_parts += [one.data]
    cursor = one.left
  }
  let vsock = vsock_field(value.vsock, cursor)?
  let pci = spend(vsock.left, 1)?
  Ok(Spent(data: bytes.concat([
    pack_i64(value.vcpus)?, bool_field(value.smt), pack_i64(value.memory)?, bool_field(value.track_dirty_pages), boot.data,
    pack_u32(value.drives.len())?, @drive_parts, pack_u32(value.interfaces.len())?, @interface_parts,
    vsock.data, bool_field(value.pci),
  ]), left: pci))
}

pure processor_field(item: Processor, left: Int) -> Result[Spent, Error] {
  let head = spend(left, 8)?
  let registers = bytes_field(item.registers, head)?
  let special = bytes_field(item.special_registers, registers.left)?
  let extended = bytes_field(item.extended_state, special.left)?
  let control = bytes_field(item.extended_control, extended.left)?
  let debug = bytes_field(item.debug_registers, control.left)?
  let apic = bytes_field(item.local_apic, debug.left)?
  let events = bytes_field(item.events, apic.left)?
  let run_state = bytes_field(item.run_state, events.left)?
  let features = bytes_field(item.features, run_state.left)?
  let msrs = bytes_field(item.msrs, features.left)?
  let tsc = spend(msrs.left, 8)?
  Ok(Spent(data: bytes.concat([
    pack_i64(item.id)?, registers.data, special.data, extended.data, control.data, debug.data,
    apic.data, events.data, run_state.data, features.data, msrs.data, pack_i64(item.tsc_khz)?,
  ]), left: tsc))
}

pure platform_field(value: Platform, left: Int) -> Result[Spent, Error] {
  let count = spend(left, 4)?
  var chips: List[Bytes] = []
  var cursor = count
  for chip in value.interrupt_chips {
    let one = bytes_field(chip, cursor)?
    chips += [one.data]
    cursor = one.left
  }
  let timer = bytes_field(value.timer, cursor)?
  let clock = bytes_field(value.clock, timer.left)?
  Ok(Spent(data: bytes.concat([
    pack_u32(value.interrupt_chips.len())?, @chips, timer.data, clock.data,
  ]), left: clock.left))
}

pure device_field(item: Device, left: Int) -> Result[Spent, Error] {
  let id = text_field(item.id, left)?
  let kind = text_field(item.kind, id.left)?
  let state = bytes_field(item.state, kind.left)?
  Ok(Spent(data: bytes.concat([id.data, kind.data, state.data]), left: state.left))
}

pure valid_table(data: Bytes, width: Int) -> Bool {
  if data.len() < 8 { return false }
  let count = bytes.read_le(data, 4, 0) ?? -1
  if count < 0 { return false }
  data.len() == 8 + width * count
}

pure cpuid_width(data: Bytes) -> Result[Int, Error] {
  if data.len() < 8 { return Err(invalid("CPUID table")) }
  let count = bytes.read_le(data, 4, 0) ?? -1
  if count < 0 or count > MAX_CPUID_ENTRIES or data.len() != 8 + ENTRY * count { return Err(invalid("CPUID table")) }
  var seen: Map[Int] = {}
  for position in range(count) {
    let start = 8 + position * ENTRY
    let function = bytes.read_le(data, 4, start) ?? -1
    let index = bytes.read_le(data, 4, start + 4) ?? -1
    if index != 0 and (function == 0 or function == 1 or function == EXTENDED_LEAF) { return Err(invalid("CPUID table")) }
    let key = f"{function}:{index}"
    if key in seen { return Err(invalid("CPUID table")) }
    seen[key] = 1
  }
  Ok(count)
}

pure cpuid_find(data: Bytes, function: Int, index: Int) -> Result[Int?, Error] {
  let count = cpuid_width(data)?
  var position = 0
  while position < count {
    let start = 8 + position * ENTRY
    let found_function = bytes.read_le(data, 4, start) ?? -1
    let found_index = bytes.read_le(data, 4, start + 4) ?? -1
    if found_function == function and found_index == index { return Ok(start) }
    position += 1
  }
  Ok(null)
}

pure cpuid_register(data: Bytes, function: Int, index: Int, register: Int) -> Result[Int?, Error] {
  let found = cpuid_find(data, function, index)?
  if found == null { return Ok(null) }
  let at = (found ?? 0) + 12 + register * 4
  let value = bytes.read_le(data, 4, at)
  if value == null { return Err(invalid("CPUID entry")) }
  Ok(value)
}

pure vendor_mismatch(saved: Bytes, offered: Bytes, register: Int) -> Result[Bool, Error] {
  let left = cpuid_register(saved, 0, 0, register)?
  let right = cpuid_register(offered, 0, 0, register)?
  if left == null or right == null { return Err(unsupported("CPUID vendor")) }
  Ok((left ?? 0) != (right ?? 0))
}

pure missing_bits(saved: Bytes, offered: Bytes, function: Int, index: Int, register: Int, ignored: Int) -> Result[Bool, Error] {
  let saved_value = cpuid_register(saved, function, index, register)?
  let offered_value = cpuid_register(offered, function, index, register)?
  let wanted = (saved_value ?? 0).clear_bits(ignored)
  let present = offered_value ?? 0
  Ok(wanted.bit_and(present) != wanted)
}

pure leaf_indexes(data: Bytes, function: Int) -> Result[List[Int], Error] {
  let count = cpuid_width(data)?
  var found: List[Int] = []
  for position in range(count) {
    let start = 8 + position * ENTRY
    if (bytes.read_le(data, 4, start) ?? -1) == function {
      let index = bytes.read_le(data, 4, start + 4) ?? -1
      if !(index in found) { found += [index] }
    }
  }
  Ok(found)
}

pure take_u32(data: Bytes, at: Int) -> Result[IntTaken, Error] {
  if at < 0 or at > data.len() or data.len() - at < 4 { return Err(invalid("truncated")) }
  match bytes.unpack_le(data, 4, offset: at) {
    Ok(value) => Ok(IntTaken(value: value, at: at + 4))
    else => Err(invalid("truncated"))
  }
}

pure take_i64(data: Bytes, at: Int) -> Result[IntTaken, Error] {
  if at < 0 or at > data.len() or data.len() - at < 8 { return Err(invalid("truncated")) }
  match bytes.unpack_signed(data, at, 8, "little") {
    Ok(value) => Ok(IntTaken(value: value, at: at + 8))
    else => Err(invalid("truncated"))
  }
}

pure take_bool(data: Bytes, at: Int) -> Result[BoolTaken, Error] {
  if at < 0 or at >= data.len() { return Err(invalid("truncated")) }
  let byte = data.byte_at(at) ?? 2
  if byte == 0 { return Ok(BoolTaken(value: false, at: at + 1)) }
  if byte == 1 { return Ok(BoolTaken(value: true, at: at + 1)) }
  Err(invalid("boolean"))
}

pure take_bytes(data: Bytes, at: Int) -> Result[BytesTaken, Error] {
  let length = take_u32(data, at)?
  let start = length.at
  if length.value > data.len() - start { return Err(invalid("truncated")) }
  Ok(BytesTaken(value: data[start..start + length.value], at: start + length.value))
}

pure take_text(data: Bytes, at: Int) -> Result[TextTaken, Error] {
  let part = take_bytes(data, at)?
  match part.value.utf8() {
    Ok(value) => Ok(TextTaken(value: value, at: part.at))
    else => Err(invalid("text"))
  }
}

pure take_path(data: Bytes, at: Int) -> Result[PathTaken, Error] {
  let part = take_bytes(data, at)?
  if part.value.len() > MAX_PATH_BYTES { return Err(invalid("path")) }
  match Path.parse_bytes(part.value) {
    Ok(value) => Ok(PathTaken(value: value, at: part.at))
    else => Err(invalid("path"))
  }
}

pure take_count(data: Bytes, at: Int, least: Int) -> Result[IntTaken, Error] {
  let taken = take_u32(data, at)?
  if taken.value > (data.len() - taken.at) / least { return Err(invalid("count")) }
  Ok(taken)
}

pure take_optional_bytes(data: Bytes, at: Int) -> Result[BytesOptionTaken, Error] {
  let present = take_bool(data, at)?
  if present.value {
    let part = take_bytes(data, present.at)?
    Ok(BytesOptionTaken(value: part.value, at: part.at))
  } else {
    Ok(BytesOptionTaken(value: null, at: present.at))
  }
}

pure take_optional_text(data: Bytes, at: Int) -> Result[TextOptionTaken, Error] {
  let present = take_bool(data, at)?
  if present.value {
    let part = take_text(data, present.at)?
    Ok(TextOptionTaken(value: part.value, at: part.at))
  } else {
    Ok(TextOptionTaken(value: null, at: present.at))
  }
}

pure take_optional_path(data: Bytes, at: Int) -> Result[PathOptionTaken, Error] {
  let present = take_bool(data, at)?
  if present.value {
    let part = take_path(data, present.at)?
    Ok(PathOptionTaken(value: part.value, at: part.at))
  } else {
    Ok(PathOptionTaken(value: null, at: present.at))
  }
}

pure take_boot_option(data: Bytes, at: Int) -> Result[BootOptionTaken, Error] {
  let present = take_bool(data, at)?
  if !present.value { return Ok(BootOptionTaken(value: null, at: present.at)) }
  let kernel = take_path(data, present.at)?
  let initrd = take_optional_path(data, kernel.at)?
  let arguments = take_text(data, initrd.at)?
  if arguments.value.byte_len() >= layout.COMMAND_LINE_MAX { return Err(invalid("boot arguments")) }
  Ok(BootOptionTaken(
    value: machine.BootSource(kernel: kernel.value, initrd: initrd.value, arguments: arguments.value), at: arguments.at,
  ))
}

pure take_vsock_option(data: Bytes, at: Int) -> Result[VsockOptionTaken, Error] {
  let present = take_bool(data, at)?
  if !present.value { return Ok(VsockOptionTaken(value: null, at: present.at)) }
  let cid = take_i64(data, present.at)?
  if cid.value < 3 or cid.value > 4294967295 { return Err(invalid("vsock cid")) }
  let sock_path = take_path(data, cid.at)?
  Ok(VsockOptionTaken(value: machine.Vsock(guest_cid: cid.value, path: sock_path.value), at: sock_path.at))
}

pure take_drive(data: Bytes, at: Int) -> Result[DriveTaken, Error] {
  let id = take_text(data, at)?
  let drive_path = take_path(data, id.at)?
  let root = take_bool(data, drive_path.at)?
  let read_only = take_bool(data, root.at)?
  let partuuid = take_optional_text(data, read_only.at)?
  let writeback = take_bool(data, partuuid.at)?
  Ok(DriveTaken(
    value: machine.Drive(
      id: id.value, path: drive_path.value, root: root.value, read_only: read_only.value, partuuid: partuuid.value,
      writeback: writeback.value,
    ),
    at: writeback.at,
  ))
}

pure take_interface(data: Bytes, at: Int) -> Result[InterfaceTaken, Error] {
  let id = take_text(data, at)?
  let tap = take_text(data, id.at)?
  let mac = take_optional_bytes(data, tap.at)?
  Ok(InterfaceTaken(
    value: machine.NetworkInterface(id: id.value, tap: tap.value, mac: mac.value), at: mac.at,
  ))
}

pure take_machine(data: Bytes, at: Int) -> Result[MachineTaken, Error] {
  let vcpus = take_i64(data, at)?
  if vcpus.value < 1 or vcpus.value > machine.MAX_VCPUS { return Err(invalid("vcpus")) }
  let smt = take_bool(data, vcpus.at)?
  if smt.value and vcpus.value > 1 and vcpus.value % 2 != 0 { return Err(invalid("smt")) }
  let memory = take_i64(data, smt.at)?
  if memory.value < machine.MEBIBYTE or memory.value > MAX_MEMORY_MIB * machine.MEBIBYTE { return Err(invalid("memory")) }
  if memory.value % machine.MEBIBYTE != 0 { return Err(invalid("memory")) }
  let dirty = take_bool(data, memory.at)?
  let boot = take_boot_option(data, dirty.at)?
  let drive_count = take_count(data, boot.at, DRIVE_BYTES)?
  if drive_count.value > MAX_DRIVES { return Err(invalid("drives")) }
  var drives: List[machine.Drive] = []
  var cursor = drive_count.at
  for _ in range(drive_count.value) {
    let item = take_drive(data, cursor)?
    drives += [item.value]
    cursor = item.at
  }
  let interface_count = take_count(data, cursor, INTERFACE_BYTES)?
  if interface_count.value > MAX_INTERFACES { return Err(invalid("interfaces")) }
  var interfaces: List[machine.NetworkInterface] = []
  cursor = interface_count.at
  for _ in range(interface_count.value) {
    let item = take_interface(data, cursor)?
    interfaces += [item.value]
    cursor = item.at
  }
  let vsock = take_vsock_option(data, cursor)?
  let pci = take_bool(data, vsock.at)?
  Ok(MachineTaken(
    value: machine.Machine(
      vcpus: vcpus.value, smt: smt.value, memory: memory.value, track_dirty_pages: dirty.value, boot: boot.value, drives: drives,
      interfaces: interfaces, vsock: vsock.value, pci: pci.value,
    ),
    at: pci.at,
  ))
}

pure take_processor(data: Bytes, at: Int) -> Result[ProcessorTaken, Error] {
  let id = take_i64(data, at)?
  let registers = take_bytes(data, id.at)?
  let special = take_bytes(data, registers.at)?
  let extended = take_bytes(data, special.at)?
  let control = take_bytes(data, extended.at)?
  let debug = take_bytes(data, control.at)?
  let apic = take_bytes(data, debug.at)?
  let events = take_bytes(data, apic.at)?
  let run_state = take_bytes(data, events.at)?
  let features = take_bytes(data, run_state.at)?
  let _ = cpuid_width(features.value)?
  let msrs = take_bytes(data, features.at)?
  let tsc = take_i64(data, msrs.at)?
  Ok(ProcessorTaken(
    value: Processor(
      id: id.value, registers: registers.value, special_registers: special.value, extended_state: extended.value,
      extended_control: control.value, debug_registers: debug.value, local_apic: apic.value, events: events.value,
      run_state: run_state.value, features: features.value, msrs: msrs.value, tsc_khz: tsc.value,
    ),
    at: tsc.at,
  ))
}

pure take_platform(data: Bytes, at: Int) -> Result[PlatformTaken, Error] {
  let count = take_count(data, at, CHIP_BYTES)?
  if count.value > MAX_CHIPS { return Err(invalid("interrupt chips")) }
  var chips: List[Bytes] = []
  var cursor = count.at
  for _ in range(count.value) {
    let chip = take_bytes(data, cursor)?
    chips += [chip.value]
    cursor = chip.at
  }
  let timer = take_bytes(data, cursor)?
  let clock = take_bytes(data, timer.at)?
  Ok(PlatformTaken(
    value: Platform(interrupt_chips: chips, timer: timer.value, clock: clock.value), at: clock.at,
  ))
}

pure take_device(data: Bytes, at: Int) -> Result[DeviceTaken, Error] {
  let id = take_text(data, at)?
  let kind = take_text(data, id.at)?
  let state = take_bytes(data, kind.at)?
  Ok(DeviceTaken(value: Device(id: id.value, kind: kind.value, state: state.value), at: state.at))
}

pure take_payload(payload: Bytes) -> Result[State, Error] {
  let machine_part = take_machine(payload, 0)?
  let processor_count = take_count(payload, machine_part.at, PROCESSOR_BYTES)?
  if processor_count.value > MAX_PROCESSORS { return Err(invalid("processors")) }
  var processors: List[Processor] = []
  var cursor = processor_count.at
  for _ in range(processor_count.value) {
    let item = take_processor(payload, cursor)?
    processors += [item.value]
    cursor = item.at
  }
  let platform_part = take_platform(payload, cursor)?
  let device_count = take_count(payload, platform_part.at, DEVICE_BYTES)?
  if device_count.value > MAX_DEVICES { return Err(invalid("devices")) }
  var devices: List[Device] = []
  cursor = device_count.at
  for _ in range(device_count.value) {
    let item = take_device(payload, cursor)?
    devices += [item.value]
    cursor = item.at
  }
  let digest = take_optional_text(payload, cursor)?
  if digest.at != payload.len() { return Err(invalid("trailing data")) }
  Ok(State(
    machine: machine_part.value, processors: processors, platform: platform_part.value, devices: devices,
    memory_digest: digest.value,
  ))
}

## Refuses with Unsupported a state whose structures are not the ones this
## monitor writes. In bytes: registers 144, special registers 312, extended
## state 4096, extended control 392, debug registers 128, local APIC 1024,
## events 64, run state 4, features 8 + 40 n and msrs 8 + 16 n for the count n
## they start with, three interrupt chips of 520 each, timer 112 and clock 48.
## The processors are numbered from 0 and as many as the machine has.
export pure require_layout(state: State) -> Result[Unit, Error] {
  return Err(unsupported("processor count")) unless state.processors.len() == state.machine.vcpus
  for index in range(state.processors.len()) {
    let processor = state.processors[index]
    return Err(unsupported("processor number")) unless processor.id == index
    return Err(unsupported("registers")) unless processor.registers.len() == 144
    return Err(unsupported("special registers")) unless processor.special_registers.len() == 312
    return Err(unsupported("extended state")) unless processor.extended_state.len() == 4096
    return Err(unsupported("extended control")) unless processor.extended_control.len() == 392
    return Err(unsupported("debug registers")) unless processor.debug_registers.len() == 128
    return Err(unsupported("local APIC")) unless processor.local_apic.len() == 1024
    return Err(unsupported("events")) unless processor.events.len() == 64
    return Err(unsupported("run state")) unless processor.run_state.len() == 4
    return Err(unsupported("features")) unless valid_table(processor.features, ENTRY)
    return Err(unsupported("msrs")) unless valid_table(processor.msrs, 16)
  }
  return Err(unsupported("interrupt chips")) unless state.platform.interrupt_chips.len() == 3
  for chip in state.platform.interrupt_chips {
    return Err(unsupported("interrupt chip")) unless chip.len() == 520
  }
  return Err(unsupported("timer")) unless state.platform.timer.len() == 112
  return Err(unsupported("clock")) unless state.platform.clock.len() == 48
  Ok(())
}

## Refuses with Unsupported a processor another host cannot continue. Both are
## struct kvm_cpuid2 of exactly 8 + 40 n bytes and at most 256 entries; a table
## of another size, with a repeated function and index or with a nonzero index
## in the non-indexed leaves 0, 1 or 0x80000001 is Invalid. The vendor in leaf 0
## must be equal, and offered must have every feature bit of saved in leaf 1
## (ecx, edx), every saved leaf 7 subleaf (ebx, ecx, edx, with OSPKE ignored in
## subleaf 0) and leaf 0x80000001 (ecx, edx). A subleaf the offered table lacks
## counts as zero. OSXSAVE and OSPKE only repeat a control register and do not
## count.
export pure require_features(saved: Bytes, offered: Bytes) -> Result[Unit, Error] {
  let vendor_bad = vendor_mismatch(saved, offered, EBX)? or vendor_mismatch(saved, offered, ECX)? or vendor_mismatch(saved, offered, EDX)?
  if vendor_bad { return Err(unsupported("CPUID vendor")) }
  if missing_bits(saved, offered, 1, 0, ECX, OSXSAVE)? { return Err(unsupported("leaf 1 ecx")) }
  if missing_bits(saved, offered, 1, 0, EDX, 0)? { return Err(unsupported("leaf 1 edx")) }
  for index in leaf_indexes(saved, 7)? {
    if missing_bits(saved, offered, 7, index, EBX, 0)? { return Err(unsupported("leaf 7 ebx")) }
    if missing_bits(saved, offered, 7, index, ECX, if index == 0 { OSPKE } else { 0 })? { return Err(unsupported("leaf 7 ecx")) }
    if missing_bits(saved, offered, 7, index, EDX, 0)? { return Err(unsupported("leaf 7 edx")) }
  }
  if missing_bits(saved, offered, EXTENDED_LEAF, 0, ECX, 0)? { return Err(unsupported("leaf 0x80000001 ecx")) }
  if missing_bits(saved, offered, EXTENDED_LEAF, 0, EDX, 0)? { return Err(unsupported("leaf 0x80000001 edx")) }
  Ok(())
}

## Encodes a state. The image is at most 16 MiB: the encoder spends that budget
## field by field and refuses with Invalid before building a field that would
## not fit, except that a path is converted to bytes before its length is
## charged because the pinned runtime has no non-copying path length. More than
## machine.MAX_VCPUS processors, three interrupt chips, 19 drives, 19 network
## interfaces or 1024 device records are also Invalid.
export pure encode(state: State) -> Result[Bytes, Error] {
  if state.processors.len() > MAX_PROCESSORS { return Err(invalid("processors")) }
  if state.platform.interrupt_chips.len() > MAX_CHIPS { return Err(invalid("interrupt chips")) }
  if state.machine.drives.len() > MAX_DRIVES { return Err(invalid("drives")) }
  if state.machine.interfaces.len() > MAX_INTERFACES { return Err(invalid("interfaces")) }
  if state.devices.len() > MAX_DEVICES { return Err(invalid("devices")) }
  var cursor = MAX_STATE_BYTES - HEADER
  let described = machine_field(state.machine, cursor)?
  cursor = spend(described.left, 4)?
  var processors: List[Bytes] = []
  for item in state.processors {
    let one = processor_field(item, cursor)?
    processors += [one.data]
    cursor = one.left
  }
  let platform_part = platform_field(state.platform, cursor)?
  cursor = spend(platform_part.left, 4)?
  var devices: List[Bytes] = []
  for item in state.devices {
    let one = device_field(item, cursor)?
    devices += [one.data]
    cursor = one.left
  }
  let digest = optional_text(state.memory_digest, cursor)?
  let payload = bytes.concat([
    described.data, pack_u32(state.processors.len())?, @processors, platform_part.data,
    pack_u32(state.devices.len())?, @devices, digest.data,
  ])
  let hash_text = bytes.from_text(hash.sha256(payload).hex())
  Ok(bytes.concat([MAGIC, pack_u32(VERSION)?, bytes.zero(4)?, hash_text, payload]))
}

## Decodes a state. Truncated, altered or unknown input fails with Invalid,
## another version with Unsupported. Inputs over 16 MiB, lists longer than
## encode admits, CPUID tables not exactly 8 + 40 n bytes with at most 256
## entries or with a repeated function and index, and machine scalars outside
## the admitted ranges (vcpus 1..machine.MAX_VCPUS, smt only with one processor
## or an even count above one, memory in whole MiB from 1 MiB to 1048576 MiB,
## a vsock CID from 3 to 4294967295, boot arguments shorter than
## layout.COMMAND_LINE_MAX and paths of at most 4096 bytes) fail with Invalid.
export pure decode(data: Bytes) -> Result[State, Error] {
  if data.len() > MAX_STATE_BYTES { return Err(invalid("too large")) }
  if data.len() < HEADER { return Err(invalid("short file")) }
  if data[0..8] != MAGIC { return Err(invalid("magic")) }
  if data[12..16] != bytes.zero(4)? { return Err(invalid("padding")) }
  let version = take_u32(data, 8)?
  return Err(errors.VmmError.Unsupported(f"state version {version.value}")) unless version.value == VERSION
  let payload = data[HEADER..]
  if data[16..HEADER] != bytes.from_text(hash.sha256(payload).hex()) { return Err(invalid("digest")) }
  take_payload(payload)
}
