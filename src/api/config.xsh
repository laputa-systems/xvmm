##! The machine description, as request bodies and as one configuration file.
##! Both use the field names and defaults of Firecracker's API. A field outside
##! the profile is Unsupported, unless it is null or spells out Firecracker's
##! default: that asks for nothing.

use contracts.errors
use contracts.layout
use contracts.machine
use contracts.wire

## PUT /boot-source.
export type BootBody = {kernel_image_path: Str, initrd_path: Str?, boot_args: Str?}

## PUT /drives/{drive_id}.
export type DriveBody = {
  drive_id: Str,
  path_on_host: Str?,
  is_root_device: Bool,
  is_read_only: Bool?,
  partuuid: Str?,
  cache_type: Str?,
}

## PUT /machine-config.
export type MachineBody = {vcpu_count: Int, mem_size_mib: Int, smt: Bool?, track_dirty_pages: Bool?}

## PUT /network-interfaces/{iface_id}.
export type InterfaceBody = {iface_id: Str, host_dev_name: Str, guest_mac: Str?}

## PUT /vsock.
export type VsockBody = {guest_cid: Int, uds_path: Str}

const MAX_MEMORY_MIB = 1048576

pure room(before: machine.Machine) -> Result[Unit, Error] {
  let count = before.drives.len() + before.interfaces.len() + (if before.vsock == null { 0 } else { 1 })
  return Err(errors.VmmError.Invalid("too many devices")) if count >= layout.LAST_DEVICE_LINE - layout.FIRST_DEVICE_LINE + 1
  Ok(())
}

## The groups of fields that may carry excluded defaults.
export enum Fields {
  BootFields, MachineFields, DriveFields, DriveUpdateFields, InterfaceFields, VsockFields, SnapshotLoadFields,
}

enum CacheKind { UnsafeCache, WritebackCache }

enum FileSection {
  BootSection, MachineSection, DrivesSection, NetworkSection, VsockSection,
  BalloonSection, CpuConfigSection, DevicePassthroughSection, EnclaveSection, EntropySection,
  LoggerSection, MemoryHotplugSection, MetricsSection, MmdsConfigSection, PmemSection,
}

type Ignored = {name: Str, value: Any}

pure ignored(fields: Fields) -> List[Ignored] {
  match fields {
    BootFields => [
      Ignored(name: "firmware_path", value: null),
    ]
    MachineFields => [
      Ignored(name: "cpu_template", value: "None"),
      Ignored(name: "huge_pages", value: "None"),
      Ignored(name: "pcie_hotplug_ports", value: 0),
      Ignored(name: "gdb_socket_path", value: null),
      Ignored(name: "mem_backend", value: null),
    ]
    DriveFields => [
      Ignored(name: "socket", value: null),
      Ignored(name: "io_engine", value: "Sync"),
      Ignored(name: "rate_limiter", value: null),
      Ignored(name: "dmb_size_mib", value: null),
      Ignored(name: "discard", value: false),
      Ignored(name: "num_queues", value: 1),
      Ignored(name: "image_format", value: "Raw"),
      Ignored(name: "blk_size", value: 512),
      Ignored(name: "topology", value: null),
    ]
    DriveUpdateFields => [
      Ignored(name: "rate_limiter", value: null),
    ]
    InterfaceFields => [
      Ignored(name: "mtu", value: null),
      Ignored(name: "dmb_size_mib", value: null),
      Ignored(name: "rx_rate_limiter", value: null),
      Ignored(name: "tx_rate_limiter", value: null),
    ]
    VsockFields => [
      Ignored(name: "dmb_size_mib", value: null),
      Ignored(name: "vsock_id", value: null),
    ]
    SnapshotLoadFields => [
      Ignored(name: "network_overrides", value: []),
      Ignored(name: "vsock_override", value: null),
      Ignored(name: "drive_overrides", value: []),
      Ignored(name: "pmem_overrides", value: []),
      Ignored(name: "huge_pages", value: "Snapshot"),
    ]
  }
}

pure cache_kind(text: Str) -> Result[CacheKind, Error] {
  match text {
    "Unsafe" => Ok(UnsafeCache)
    "Writeback" => Ok(WritebackCache)
    else => Err(errors.VmmError.Invalid(f"cache type {text}"))
  }
}

pure file_section(text: Str) -> Result[FileSection, Error] {
  match text {
    "boot-source" => Ok(BootSection)
    "machine-config" => Ok(MachineSection)
    "drives" => Ok(DrivesSection)
    "network-interfaces" => Ok(NetworkSection)
    "vsock" => Ok(VsockSection)
    "balloon" => Ok(BalloonSection)
    "cpu-config" => Ok(CpuConfigSection)
    "device-passthrough" => Ok(DevicePassthroughSection)
    "enclave" => Ok(EnclaveSection)
    "entropy" => Ok(EntropySection)
    "logger" => Ok(LoggerSection)
    "memory-hotplug" => Ok(MemoryHotplugSection)
    "metrics" => Ok(MetricsSection)
    "mmds-config" => Ok(MmdsConfigSection)
    "pmem" => Ok(PmemSection)
    else => Err(errors.VmmError.Invalid(f"configuration section {text}"))
  }
}

pure asks_nothing(value: Any, default: Any) -> Bool { value == null or value == default }

## Removes out-of-profile fields whose value is null or the reference default.
export pure filtered(fields: Fields, raw: Any) -> Result[Any, Error] {
  let values = raw.require(Map[Any])?
  let rules = ignored(fields)
  var kept: Map[Any] = {}
  for {key, value} in values {
    var drop = false
    for rule in rules {
      if rule.name == key {
        return Err(errors.VmmError.Unsupported(f"the field {key}")) unless asks_nothing(value, rule.value)
        drop = true
      }
    }
    if !drop { kept[key] = value }
  }
  let shaped: Any = kept
  Ok(shaped)
}

## Checks a resource ID the way the API does.
export pure check_id(id: Str) -> Result[Str, Error] {
  if id.is_empty() { return Err(errors.VmmError.Invalid("the ID cannot be empty")) }
  if !rx"^[A-Za-z0-9_]+$".matches(id) { return Err(errors.VmmError.Invalid("the ID has invalid characters")) }
  Ok(id)
}

pure location(text: Str?) -> Path? { if let value = text { fp"{value}" } else { null } }

## Applies a boot source.
export pure with_boot(before: machine.Machine, body: BootBody) -> Result[machine.Machine, Error] {
  return Err(errors.VmmError.Invalid("a boot source needs kernel_image_path")) if body.kernel_image_path.is_empty()
  if let arguments = body.boot_args {
    return Err(errors.VmmError.Invalid("the kernel command line is too long")) if arguments.byte_len() >= layout.COMMAND_LINE_MAX
  }
  let boot = machine.BootSource(
    kernel: fp"{body.kernel_image_path}", initrd: location(body.initrd_path), arguments: body.boot_args ?? machine.DEFAULT_ARGUMENTS,
  )
  Ok({...before, boot})
}

## Applies the processor and memory settings.
export pure with_machine(before: machine.Machine, body: MachineBody) -> Result[machine.Machine, Error] {
  return Err(errors.VmmError.Invalid("the vCPU number is invalid")) if body.vcpu_count < 1 or body.vcpu_count > machine.MAX_VCPUS
  return Err(errors.VmmError.Invalid("the vCPU number is invalid")) if (body.smt ?? false) and body.vcpu_count > 1 and body.vcpu_count % 2 != 0
  return Err(errors.VmmError.Invalid("the memory size is invalid")) if body.mem_size_mib < 1 or body.mem_size_mib > MAX_MEMORY_MIB
  Ok({
    ...before, vcpus: body.vcpu_count, smt: body.smt ?? false, memory: body.mem_size_mib * machine.MEBIBYTE,
    track_dirty_pages: body.track_dirty_pages ?? false,
  })
}

## Adds a drive, or replaces the one with its id.
export pure with_drive(before: machine.Machine, body: DriveBody) -> Result[machine.Machine, Error] {
  let _ = check_id(body.drive_id)?
  guard let path = location(body.path_on_host) else { return Err(errors.VmmError.Invalid("a drive needs path_on_host")) }
  var writeback = false
  if let kind = body.cache_type {
    match cache_kind(kind)? {
      UnsafeCache => { writeback = false }
      WritebackCache => { writeback = true }
    }
  }
  let drive = machine.Drive(
    id: body.drive_id, path:, root: body.is_root_device, read_only: body.is_read_only ?? false, partuuid: body.partuuid,
    writeback: writeback,
  )
  var position = -1
  for index in range(before.drives.len()) {
    if before.drives[index].id == drive.id { position = index }
  }
  let has_root = before.drives.len() > 0 and before.drives[0].root
  if drive.root and has_root and position != 0 { return Err(errors.VmmError.Invalid("a root drive already exists")) }
  var drives: List[machine.Drive] = []
  if position < 0 {
    room(before)
    drives = if drive.root { [drive, @before.drives] } else { [@before.drives, drive] }
  } else if drive.root and position != 0 {
    for index in range(before.drives.len()) {
      drives += [if index == 0 { drive } else if index == position { before.drives[0] } else { before.drives[index] }]
    }
  } else {
    for index in range(before.drives.len()) {
      drives += [if index == position { drive } else { before.drives[index] }]
    }
  }
  Ok({...before, drives: drives})
}

pure mac(text: Str) -> Result[Bytes] {
  let parts = text.split(":")
  return Err(errors.VmmError.Invalid(f"MAC address {text}")) unless parts.len() == 6
  Ok(bytes.from_ints([wire.hex_byte(part)? for part in parts])?)
}

## Adds a network interface, or replaces the one with its id.
export pure with_interface(before: machine.Machine, body: InterfaceBody) -> Result[machine.Machine, Error] {
  let _ = check_id(body.iface_id)?
  let interface = machine.NetworkInterface(id: body.iface_id, tap: body.host_dev_name, mac: if let text = body.guest_mac { mac(text)? } else { null })
  let others = before.interfaces |> where .id != interface.id |> collect
  if others.len() == before.interfaces.len() { room(before) }
  Ok({...before, interfaces: [@others, interface]})
}

## Sets the virtio socket device.
export pure with_vsock(before: machine.Machine, body: VsockBody) -> Result[machine.Machine, Error] {
  if before.vsock == null { room(before) }
  return Err(errors.VmmError.Invalid("guest_cid is reserved")) if body.guest_cid < 3
  return Err(errors.VmmError.Invalid("guest_cid is too large")) if body.guest_cid > 4294967295
  return Err(errors.VmmError.Invalid("a vsock needs uds_path")) if body.uds_path.is_empty()
  Ok({...before, vsock: machine.Vsock(guest_cid: body.guest_cid, path: fp"{body.uds_path}")})
}

## Reads a whole configuration file.
export pure decode(text: Str) -> Result[machine.Machine, Error] {
  let sections = json.decode(text)?.require(Map[Any])?
  return Err(errors.VmmError.Invalid("the configuration has no boot-source")) unless "boot-source" in sections
  return Err(errors.VmmError.Invalid("the configuration has no drives")) unless "drives" in sections
  var described = machine.Machine()
  for name in sections.keys() {
    let body = sections.get(name)?
    let section = file_section(name)?
    match section {
      BootSection => {
        let fields = filtered(BootFields, body)?
        described = with_boot(described, fields.require_exact(BootBody)?)?
      }
      MachineSection => {
        let fields = filtered(MachineFields, body)?
        described = with_machine(described, fields.require_exact(MachineBody)?)?
      }
      DrivesSection => {
        for drive in body.require(List[Any])? {
          let fields = filtered(DriveFields, drive)?
          described = with_drive(described, fields.require_exact(DriveBody)?)?
        }
      }
      NetworkSection => {
        for interface in body.require(List[Any])? {
          let fields = filtered(InterfaceFields, interface)?
          described = with_interface(described, fields.require_exact(InterfaceBody)?)?
        }
      }
      VsockSection => {
        let fields = filtered(VsockFields, body)?
        described = with_vsock(described, fields.require_exact(VsockBody)?)?
      }
      else => {
        if body == null { continue }
        if section == PmemSection or section == DevicePassthroughSection {
          if body.require(List[Any])?.is_empty() { continue }
        }
        return Err(errors.VmmError.Unsupported(f"configuration section {name}"))
      }
    }
  }
  return Err(errors.VmmError.Invalid("the configuration has no boot-source")) if described.boot == null
  Ok(described)
}
