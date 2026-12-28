##! What the first processor finds in RAM: the memory map, the ACPI tables and
##! the information block of the PVH or the 64-bit Linux boot protocol.

use boot.x86.image
use contracts.errors
use contracts.layout
use contracts.machine
use contracts.wire
use memory.guest

const USABLE = 1
const RESERVED = 2
const ACPI_HEADER = 36
const RSDP_LENGTH = 36
const OEM_ID = "XVMM  "
# AML devices for the serial port (PNP0501) and the i8042 (PNP0303).
const COM1_AML = b"\x5b\x82\x43\x04\x2e\x5f\x53\x42\x5f\x43\x4f\x4d\x31\x08\x5f\x48\x49\x44\x0c\x41\xd0\x05\x01\x08\x5f\x55\x49\x44\x0a\x00\x08\x5f\x44\x44\x4e\x0d\x43\x4f\x4d\x31\x00\x08\x5f\x43\x52\x53\x11\x16\x0a\x13\x89\x06\x00\x03\x01\x04\x00\x00\x00\x47\x01\xf8\x03\xf8\x03\x01\x08\x79\x00"
const PS2_AML = b"\x5b\x82\x43\x04\x2e\x5f\x53\x42\x5f\x50\x53\x32\x5f\x08\x5f\x48\x49\x44\x0c\x41\xd0\x03\x03\x14\x09\x5f\x53\x54\x41\x00\xa4\x0a\x0f\x08\x5f\x43\x52\x53\x11\x1e\x0a\x1b\x47\x01\x60\x00\x60\x00\x01\x01\x47\x01\x64\x00\x64\x00\x01\x01\x89\x06\x00\x03\x01\x01\x00\x00\x00\x79\x00"

## An entry of the memory map; kind is an E820 type.
export type Region = {address: Int, length: Int, kind: Int}

## Where the initial RAM disk lies in guest memory.
export type Disk = {address: Int, length: Int}

## The memory map both protocols report.
export pure memory_map(ram: List[guest.Range]) -> List[Region] {
  let first = ram[0]
  let fixed = [
    Region(address: 0, length: layout.EBDA, kind: USABLE),
    Region(address: layout.EBDA, length: layout.SYSTEM_END - layout.EBDA, kind: RESERVED),
    Region(address: layout.PCI_CONFIG, length: layout.PCI_CONFIG_SIZE, kind: RESERVED),
    Region(address: layout.KERNEL_MIN, length: first.length - layout.KERNEL_MIN, kind: USABLE),
  ]
  [@fixed, @[Region(address: range.start, length: range.length, kind: USABLE) for range in ram[1..]]]
}

## Where an initial disk of this size goes: the last pages of low RAM.
export pure disk_address(ram: guest.Memory, kernel: image.Image, size: Int) -> Result[Int, Error] {
  let address = (ram.ranges[0].length - size) / 4096 * 4096
  return Err(errors.VmmError.Invalid("the initial disk does not fit in memory")) if size > ram.ranges[0].length or address < kernel.end
  Ok(address)
}

pure checksum(data: Bytes) -> Int {
  var sum = 0
  for octet in data { sum = (sum + octet) % 256 }
  (256 - sum) % 256
}

pure table(signature: Str, revision: Int, table_id: Str, body: Bytes) -> Result[Bytes, Error] {
  let name = bytes.from_text(signature)
  let identity = bytes.from_text(table_id)
  return Err(errors.VmmError.Invalid(f"ACPI signature {signature}")) unless name.len() == 4
  return Err(errors.VmmError.Invalid(f"ACPI table id {table_id}")) unless identity.len() == 8
  let data = bytes.concat([
    name, bytes.pack_le(ACPI_HEADER + body.len(), 4)?, bytes.from_ints([revision, 0])?, bytes.from_text(OEM_ID),
    identity, bytes.pack_le(0, 4)?, bytes.from_text("XVMM"), bytes.pack_le(1, 4)?, body,
  ])
  wire.put(data, 9, checksum(data), 1)
}

## Writes the ACPI tables for cpus processors, with the RSDP at SYSTEM_END.
export proc write_acpi(ram: guest.Memory, cpus: Int) -> Result[Unit, Error] {
  return Err(errors.VmmError.Invalid(f"ACPI processor count {cpus}")) if cpus < 1 or cpus > machine.MAX_VCPUS
  let dsdt = table("DSDT", 2, "XVMMDSDT", bytes.concat([COM1_AML, PS2_AML]))?
  var fadt_body = bytes.zero(240)?
  fadt_body = wire.put(fadt_body, 4, layout.EBDA, 4)?    # dsdt at 0x028
  fadt_body = wire.put(fadt_body, 73, 4, 2)?             # iapc_boot_arch at 0x06d, no VGA
  fadt_body = wire.put(fadt_body, 76, 1048624, 4)?       # flags at 0x070: 0x100030
  fadt_body = wire.put(fadt_body, 95, 5, 1)?             # fadt_minor_version at 0x083
  fadt_body = wire.put(fadt_body, 104, layout.EBDA, 8)?  # x_dsdt at 0x08c
  let fadt = table("FACP", 6, "XVMMFADT", fadt_body)?
  let entries = collect {
    for index in range(cpus) {
      yield bytes.concat([bytes.from_ints([0, 8, index, index])?, bytes.pack_le(1, 4)?])
    }
  }
  let madt = table("APIC", 6, "XVMMMADT", bytes.concat([
    bytes.pack_le(layout.LOCAL_APIC, 4)?, bytes.pack_le(0, 4)?,
    bytes.from_ints([1, 12, 0, 0])?, bytes.pack_le(layout.IOAPIC, 4)?, bytes.pack_le(0, 4)?, bytes.concat(entries),
  ]))?
  let fadt_address = layout.EBDA + dsdt.len()
  let madt_address = fadt_address + fadt.len()
  let xsdt_address = madt_address + madt.len()
  let xsdt = table("XSDT", 1, "XVMMXSDT", bytes.concat([
    bytes.pack_le(fadt_address, 8)?, bytes.pack_le(madt_address, 8)?,
  ]))?
  return Err(errors.VmmError.Invalid("the ACPI tables do not fit")) if xsdt_address >= layout.SYSTEM_END
  return Err(errors.VmmError.Invalid("the ACPI tables do not fit")) if xsdt.len() > layout.SYSTEM_END - xsdt_address
  var rsdp = bytes.concat([
    bytes.from_text("RSD PTR "), bytes.from_ints([0])?, bytes.from_text(OEM_ID), bytes.from_ints([2])?,
    bytes.pack_le(0, 4)?, bytes.pack_le(RSDP_LENGTH, 4)?, bytes.pack_le(xsdt_address, 8)?, bytes.zero(4)?,
  ])
  rsdp = wire.put(rsdp, 8, checksum(rsdp[..20]), 1)?
  guest.write(ram, layout.EBDA, dsdt)
  guest.write(ram, fadt_address, fadt)
  guest.write(ram, madt_address, madt)
  guest.write(ram, xsdt_address, xsdt)
  guest.write(ram, layout.SYSTEM_END, wire.put(rsdp, 32, checksum(rsdp), 1)?)
}

## Writes the PVH start information and returns its address.
export proc write_pvh(ram: guest.Memory, disk: Disk?) -> Result[Int, Error] {
  let regions = memory_map(ram.ranges)
  let entries = collect {
    for region in regions {
      yield bytes.concat([bytes.pack_le(region.address, 8)?, bytes.pack_le(region.length, 8)?, bytes.pack_le(region.kind, 4)?, bytes.zero(4)?])
    }
  }
  guest.write(ram, layout.PVH_MEMORY_MAP, bytes.concat(entries))
  if let placed = disk {
    guest.write(ram, layout.PVH_MODULES, bytes.concat([bytes.pack_le(placed.address, 8)?, bytes.pack_le(placed.length, 8)?, bytes.zero(16)?]))
  }
  let modules = if disk == null { 0 } else { 1 }
  guest.write(ram, layout.PVH_START_INFO, bytes.concat([
    bytes.pack_le(862897528, 4)?, bytes.pack_le(1, 4)?, bytes.zero(4)?, bytes.pack_le(modules, 4)?,
    bytes.pack_le(if modules == 0 { 0 } else { layout.PVH_MODULES }, 8)?, bytes.pack_le(layout.COMMAND_LINE, 8)?,
    bytes.pack_le(layout.SYSTEM_END, 8)?,
    bytes.pack_le(layout.PVH_MEMORY_MAP, 8)?, bytes.pack_le(regions.len(), 4)?, bytes.zero(4)?,
  ]))
  Ok(layout.PVH_START_INFO)
}

## Writes the 64-bit boot protocol's zero page and returns its address.
export proc write_linux(ram: guest.Memory, disk: Disk?, command_line_size: Int) -> Result[Int, Error] {
  let regions = memory_map(ram.ranges)
  var page = bytes.zero(4096)?
  let placed = disk ?? Disk(address: 0, length: 0)
  # acpi_rsdp_addr at 0x070.
  let fields = [
    {at: 112, width: 8, value: layout.SYSTEM_END},
    {at: 488, width: 1, value: regions.len()}, {at: 510, width: 2, value: 43605}, {at: 514, width: 4, value: 1400005704},
    {at: 528, width: 1, value: 255}, {at: 536, width: 4, value: placed.address}, {at: 540, width: 4, value: placed.length},
    {at: 552, width: 4, value: layout.COMMAND_LINE}, {at: 560, width: 4, value: 16777216}, {at: 568, width: 4, value: command_line_size},
  ]
  for field in fields { page = wire.put(page, field.at, field.value, field.width)? }
  let entries = collect {
    for region in regions {
      yield bytes.concat([bytes.pack_le(region.address, 8)?, bytes.pack_le(region.length, 8)?, bytes.pack_le(region.kind, 4)?])
    }
  }
  guest.write(ram, layout.ZERO_PAGE, wire.splice(page, 720, bytes.concat(entries))?)
  Ok(layout.ZERO_PAGE)
}
