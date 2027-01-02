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

# Name (\_S5, Package (2) { 0, 0 }): the S5 sleep type the guest writes to
# sleep_control, paired with SLP_EN, to power off (ACPI 6.5 section 7.4.2.6).
const S5_AML = b"\x08\x5f\x53\x35\x5f\x12\x04\x02\x00\x00"

# A SystemIO Generic Address Structure for an 8-bit register at port; the
# sleep registers are one byte wide (ACPI 6.5 section 4.8.3.7, table 5.9).
pure sleep_address(port: Int) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.from_ints([1, 8, 0, 1])?, bytes.pack_le(port, 8)?]))
}

# AML encoders for the PCI host bridge \_SB_.PC00 that Linux enumerates PCI
# through (ACPI 6.5 section 20). Its _CRS resource template gives bus 0, the
# legacy 0xcf8 configuration ports, the ECAM window at PCI_CONFIG and the
# MMIO32 window the board maps BARs in; _PRT names every slot.
pure aml_length(body: Bytes) -> Result[Bytes, Error] {
  let one = body.len() + 1
  if one < 64 { return Ok(bytes.pack_le(one, 1)?) }
  let two = body.len() + 2
  return Err(errors.VmmError.Invalid("ACPI package too long")) if two >= 4096
  Ok(bytes.from_ints([64 + two % 16, two / 16])?)
}

pure aml_name(name: Bytes, value: Bytes) -> Bytes { bytes.concat([bytes.from_ints([8])?, name, value]) }

pure aml_method(name: Bytes, arguments: Int, body: Bytes) -> Result[Bytes, Error] {
  let inner = bytes.concat([name, bytes.from_ints([arguments])?, body])
  Ok(bytes.concat([bytes.from_ints([20])?, aml_length(inner)?, inner]))
}

pure aml_device(name: Bytes, body: Bytes) -> Result[Bytes, Error] {
  let inner = bytes.concat([name, body])
  Ok(bytes.concat([bytes.from_ints([91, 130])?, aml_length(inner)?, inner]))
}

pure aml_buffer(resources: Bytes) -> Result[Bytes, Error] {
  let size = resources.len() + 2
  let sized = if size < 256 {
    bytes.concat([bytes.from_ints([10, size])?, resources, bytes.from_ints([121, 0])?])
  } else {
    bytes.concat([bytes.from_ints([12])?, bytes.pack_le(size, 4)?, resources, bytes.from_ints([121, 0])?])
  }
  Ok(bytes.concat([bytes.from_ints([17])?, aml_length(sized)?, sized]))
}

# One Address Space Resource Descriptor: kind 0 memory, 1 IO, 2 bus; descriptor
# 0x88 word, 0x8a qword. flags is the type-specific byte: read-write
# non-cacheable 1, read-write prefetchable 7, whole IO range 3, bus 0.
pure aml_space(descriptor: Int, kind: Int, flags: Int, low: Int, high: Int, width: Int) -> Result[Bytes, Error] {
  var data = bytes.from_ints([kind, 12, flags])?
  for value in [0, low, high, 0, high - low + 1] { data = bytes.concat([data, bytes.pack_le(value, width)?]) }
  Ok(bytes.concat([bytes.from_ints([descriptor])?, bytes.pack_le(data.len(), 2)?, data]))
}

# _PRT routes INTx of slot N (BDF {device << 16} | 0xffff) to the legacy
# interrupt 0, as Firecracker lists the unfilled slots.
pure pci_prt() -> Result[Bytes, Error] {
  var entries = b""
  for slot in range(32) {
    var inner = bytes.from_ints([4])?
    inner = bytes.concat([inner, bytes.from_ints([12])?, bytes.pack_le(slot * 65536 + 65535, 4)?, b"\x0a\x00\x0a\x00\x0a\x00"])
    entries = bytes.concat([entries, bytes.from_ints([18])?, aml_length(inner)?, inner])
  }
  let body = bytes.concat([bytes.from_ints([32])?, entries])
  Ok(bytes.concat([bytes.from_ints([18])?, aml_length(body)?, body]))
}

pure pci_root_aml() -> Result[Bytes, Error] {
  var body = bytes.concat([aml_name(b"_HID", b"\x0c\x41\xd0\x0a\x08"), aml_name(b"_CID", b"\x0c\x41\xd0\x0a\x03")])
  body = bytes.concat([body, aml_name(b"_ADR", b"\x00"), aml_name(b"_SEG", bytes.from_ints([11, 0, 0])?)])
  body = bytes.concat([body, aml_name(b"_UID", b"\x00"), aml_name(b"_CCA", b"\x01"), aml_name(b"SUPP", b"\x00")])
  body = bytes.concat([body, aml_method(b"_PXM", 0, b"\xa4\x0c\x00\x00\x00\x00")?, aml_method(b"_OSC", 4, b"\xa4\x6b")?])
  var resources = aml_space(136, 2, 0, 0, 0, 2)?
  resources = bytes.concat([resources, b"\x47\x01\xf8\x0c\xf8\x0c\x01\x08"])
  resources = bytes.concat([resources, b"\x86\x09\x00\x01", bytes.pack_le(layout.PCI_CONFIG, 4)?, bytes.pack_le(1048576, 4)?])
  resources = bytes.concat([resources, aml_space(138, 0, 1, layout.MMIO_DEVICES, layout.PCI_CONFIG - 1, 8)?])
  resources = bytes.concat([resources, aml_space(136, 1, 3, 0, 3319, 2)?])
  resources = bytes.concat([resources, aml_space(136, 1, 3, 3328, 65535, 2)?])
  body = bytes.concat([body, aml_name(b"_CRS", aml_buffer(resources)?), aml_name(b"_PRT", pci_prt()?)])
  aml_device(b"\x2e_SB_PC00", body)
}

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

## Writes the ACPI tables for cpus processors, with the RSDP at SYSTEM_END. A
## machine with PCI devices gets the host bridge in its DSDT and the MCFG table
## in its XSDT.
export proc write_acpi(ram: guest.Memory, cpus: Int, pci: Bool) -> Result[Unit, Error] {
  return Err(errors.VmmError.Invalid(f"ACPI processor count {cpus}")) if cpus < 1 or cpus > machine.MAX_VCPUS
  let tables_body = if pci { bytes.concat([COM1_AML, PS2_AML, S5_AML, pci_root_aml()?]) } else { bytes.concat([COM1_AML, PS2_AML, S5_AML]) }
  let dsdt = table("DSDT", 2, "XVMMDSDT", tables_body)?
  var fadt_body = bytes.zero(240)?
  fadt_body = wire.put(fadt_body, 4, layout.EBDA, 4)?    # dsdt at 0x028
  fadt_body = wire.put(fadt_body, 73, 4, 2)?             # iapc_boot_arch at 0x06d, no VGA
  fadt_body = wire.put(fadt_body, 76, 1048624, 4)?       # flags at 0x070: 0x100030
  fadt_body = wire.put(fadt_body, 95, 5, 1)?             # fadt_minor_version at 0x083
  fadt_body = wire.put(fadt_body, 104, layout.EBDA, 8)?  # x_dsdt at 0x08c
  fadt_body = wire.splice(fadt_body, 208, sleep_address(layout.SLEEP_CONTROL_PORT)?)?  # sleep_control_reg at 0x0f4
  fadt_body = wire.splice(fadt_body, 220, sleep_address(layout.SLEEP_STATUS_PORT)?)?   # sleep_status_reg at 0x100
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
  let mcfg = if pci {
    table("MCFG", 1, "XVMMMCFG", bytes.concat([
      bytes.zero(8)?, bytes.pack_le(layout.PCI_CONFIG, 8)?, bytes.pack_le(0, 2)?, bytes.from_ints([0, 0])?, bytes.zero(4)?,
    ]))?
  } else { null }
  let fadt_address = layout.EBDA + dsdt.len()
  let madt_address = fadt_address + fadt.len()
  let mcfg_address = madt_address + madt.len()
  let xsdt_address = mcfg_address + (if let data = mcfg { data.len() } else { 0 })
  let xsdt_body = if let data = mcfg {
    bytes.concat([bytes.pack_le(fadt_address, 8)?, bytes.pack_le(madt_address, 8)?, bytes.pack_le(mcfg_address, 8)?])
  } else {
    bytes.concat([bytes.pack_le(fadt_address, 8)?, bytes.pack_le(madt_address, 8)?])
  }
  let xsdt = table("XSDT", 1, "XVMMXSDT", xsdt_body)?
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
  if let data = mcfg { guest.write(ram, mcfg_address, data) }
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

## Writes the 64-bit boot protocol's zero page and returns its address. setup is
## the bzImage setup_header that seeds the header fields, null for ELF.
export proc write_linux(ram: guest.Memory, disk: Disk?, command_line_size: Int, setup: Bytes?) -> Result[Int, Error] {
  let regions = memory_map(ram.ranges)
  var page = bytes.zero(4096)?
  if let header = setup { page = wire.splice(page, 497, header)? }
  let placed = disk ?? Disk(address: 0, length: 0)
  # acpi_rsdp_addr at 0x070.
  let fields = [
    {at: 112, width: 8, value: layout.SYSTEM_END},
    {at: 488, width: 1, value: regions.len()}, {at: 510, width: 2, value: 43605}, {at: 514, width: 4, value: 1400005704},
    {at: 528, width: 1, value: 255}, {at: 552, width: 4, value: layout.COMMAND_LINE},
    {at: 568, width: 4, value: command_line_size},
  ]
  for field in fields { page = wire.put(page, field.at, field.value, field.width)? }
  # ramdisk_image at 0x218 and ramdisk_size at 0x21c: the placed disk or zero,
  # never the setup header's own values.
  page = wire.put(page, 536, placed.address, 4)?
  page = wire.put(page, 540, placed.length, 4)?
  if setup == null { page = wire.put(page, 560, 16777216, 4)? }
  let entries = collect {
    for region in regions {
      yield bytes.concat([bytes.pack_le(region.address, 8)?, bytes.pack_le(region.length, 8)?, bytes.pack_le(region.kind, 4)?])
    }
  }
  guest.write(ram, layout.ZERO_PAGE, wire.splice(page, 720, bytes.concat(entries))?)
  Ok(layout.ZERO_PAGE)
}
