##! What the first processor finds in RAM: the memory map and the information
##! block of the PVH or the 64-bit Linux boot protocol.

use boot.x86.image
use contracts.errors
use contracts.layout
use contracts.wire
use memory.guest

const USABLE = 1
const RESERVED = 2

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
    bytes.pack_le(if modules == 0 { 0 } else { layout.PVH_MODULES }, 8)?, bytes.pack_le(layout.COMMAND_LINE, 8)?, bytes.zero(8)?,
    bytes.pack_le(layout.PVH_MEMORY_MAP, 8)?, bytes.pack_le(regions.len(), 4)?, bytes.zero(4)?,
  ]))
  Ok(layout.PVH_START_INFO)
}

## Writes the 64-bit boot protocol's zero page and returns its address.
export proc write_linux(ram: guest.Memory, disk: Disk?, command_line_size: Int) -> Result[Int, Error] {
  let regions = memory_map(ram.ranges)
  var page = bytes.zero(4096)?
  let placed = disk ?? Disk(address: 0, length: 0)
  let fields = [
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
