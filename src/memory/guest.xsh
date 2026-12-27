##! Guest RAM: ranges of guest-physical addresses backed by one host mapping.
##! Every access is checked against the ranges; nothing outside them is reachable.

use contracts.errors
use contracts.layout

## Guest addresses from start, backed by the map from offset.
export type Range = {start: Int, length: Int, offset: Int}

## Guest memory. size is the sum of its ranges, which ascend and do not overlap.
export type Memory = {map: SharedMap, size: Int, ranges: List[Range]}

## The guest ranges of a RAM size: below the device window, and the rest above 4 GiB.
export pure ranges(size: Int) -> List[Range] {
  if size <= layout.LOW_MEMORY_END {
    return [Range(start: 0, length: size, offset: 0)]
  }
  [
    Range(start: 0, length: layout.LOW_MEMORY_END, offset: 0),
    Range(start: layout.HIGH_MEMORY, length: size - layout.LOW_MEMORY_END, offset: layout.LOW_MEMORY_END),
  ]
}

## The host offset of a guest range that lies within one RAM range.
export pure locate(ram: List[Range], address: Int, length: Int) -> Result[Int, Error] {
  for range in ram {
    if address >= range.start and length >= 0 and length <= range.length and address - range.start <= range.length - length {
      return Ok(range.offset + address - range.start)
    }
  }
  Err(errors.VmmError.Guest(f"address {address} length {length} is not RAM"))
}

## Allocates zeroed RAM in an unnamed file below dir.
export proc allocate(dir: Path, size: Int) -> Result[Memory, Error] {
  let path = fs.temp_sibling(dir / "memory")?
  let file = fs.open_file(path, create: true)?
  path.remove()
  file.resize(size)
  let map = fs.map_shared(file, size)?
  file.close()
  Ok(Memory(map:, size:, ranges: ranges(size)))
}

## Copies bytes out of guest RAM.
export proc read(memory: Memory, address: Int, length: Int) -> Result[Bytes, Error] {
  memory.map.read_at(locate(memory.ranges, address, length)?, length)
}

## Copies bytes into guest RAM.
export proc write(memory: Memory, address: Int, data: Bytes) -> Result[Unit, Error] {
  memory.map.write_at(locate(memory.ranges, address, data.len())?, data)
}
