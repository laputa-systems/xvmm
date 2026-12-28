##! The machine description, as request bodies and as one configuration file.
##! Both use the field names and defaults of Firecracker's API. A field outside
##! the profile is Unsupported, unless it is null or spells out Firecracker's
##! default: that asks for nothing.

use contracts.errors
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
export type MachineBody = {vcpu_count: Int, mem_size_mib: Int, track_dirty_pages: Bool?}

## PUT /network-interfaces/{iface_id}.
export type InterfaceBody = {iface_id: Str, host_dev_name: Str, guest_mac: Str?}

## PUT /vsock.
export type VsockBody = {guest_cid: Int, uds_path: Str}

pure location(text: Str?) -> Path? { if let value = text { fp"{value}" } else { null } }

## Applies a boot source.
export pure with_boot(before: machine.Machine, body: BootBody) -> Result[machine.Machine, Error] {
  let boot = machine.BootSource(
    kernel: fp"{body.kernel_image_path}", initrd: location(body.initrd_path), arguments: body.boot_args ?? machine.DEFAULT_ARGUMENTS,
  )
  Ok({...before, boot})
}

## Applies the processor and memory settings.
export pure with_machine(before: machine.Machine, body: MachineBody) -> Result[machine.Machine, Error] {
  return Err(errors.VmmError.Invalid("the vCPU number is invalid")) if body.vcpu_count < 1 or body.vcpu_count > machine.MAX_VCPUS
  return Err(errors.VmmError.Invalid("the memory size is invalid")) if body.mem_size_mib < 1 or body.mem_size_mib > 1048576
  Ok({...before, vcpus: body.vcpu_count, memory: body.mem_size_mib * machine.MEBIBYTE, track_dirty_pages: body.track_dirty_pages ?? false})
}

## Adds a drive, or replaces the one with its id.
export pure with_drive(before: machine.Machine, body: DriveBody) -> Result[machine.Machine, Error] {
  guard let path = location(body.path_on_host) else { return Err(errors.VmmError.Invalid("a drive needs path_on_host")) }
  let drive = machine.Drive(
    id: body.drive_id, path:, root: body.is_root_device, read_only: body.is_read_only ?? false, partuuid: body.partuuid,
    writeback: body.cache_type == "Writeback",
  )
  let others = before.drives |> where .id != drive.id |> collect
  Ok({...before, drives: if drive.root { [drive, @others] } else { [@others, drive] }})
}

pure mac(text: Str) -> Result[Bytes] {
  let parts = text.split(":")
  return Err(errors.VmmError.Invalid(f"MAC address {text}")) unless parts.len() == 6
  Ok(bytes.from_ints([wire.hex_byte(part)? for part in parts])?)
}

## Adds a network interface, or replaces the one with its id.
export pure with_interface(before: machine.Machine, body: InterfaceBody) -> Result[machine.Machine, Error] {
  let interface = machine.NetworkInterface(id: body.iface_id, tap: body.host_dev_name, mac: if let text = body.guest_mac { mac(text)? } else { null })
  Ok({...before, interfaces: [@(before.interfaces |> where .id != interface.id |> collect), interface]})
}

## Sets the virtio socket device.
export pure with_vsock(before: machine.Machine, body: VsockBody) -> Result[machine.Machine, Error] {
  return Err(errors.VmmError.Invalid("guest_cid is reserved")) if body.guest_cid < 3
  Ok({...before, vsock: machine.Vsock(guest_cid: body.guest_cid, path: fp"{body.uds_path}")})
}

## Reads a whole configuration file.
export pure decode(text: Str) -> Result[machine.Machine, Error] {
  let sections = json.decode(text)?.require(Map[Any])?
  var described = machine.Machine()
  for name in sections.keys() {
    let body = sections.get(name)?
    match name {
      "boot-source" => { described = with_boot(described, body.require_exact(BootBody)?)? }
      "machine-config" => { described = with_machine(described, body.require_exact(MachineBody)?)? }
      "drives" => { for drive in body.require_exact(List[DriveBody])? { described = with_drive(described, drive)? } }
      "network-interfaces" => { for interface in body.require_exact(List[InterfaceBody])? { described = with_interface(described, interface)? } }
      "vsock" => { described = with_vsock(described, body.require_exact(VsockBody)?)? }
      else => { return Err(errors.VmmError.Unsupported(f"configuration section {name}")) }
    }
  }
  return Err(errors.VmmError.Invalid("the configuration has no boot-source")) if described.boot == null
  Ok(described)
}
