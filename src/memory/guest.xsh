##! Guest RAM: ranges of guest-physical addresses backed by one host mapping.
##! Every access is checked against the ranges; nothing outside them is reachable.

use contracts.errors
use contracts.layout

const PAGE = 4096
const BIT = [1, 2, 4, 8, 16, 32, 64, 128]

## Guest addresses from start, backed by the map from offset.
export type Range = {start: Int, length: Int, offset: Int}

## Guest memory. size is the sum of its ranges, which ascend and do not overlap.
## dirty marks the pages the monitor itself wrote, for differential snapshots.
export type Memory = {map: SharedMap, size: Int, ranges: List[Range], dirty: SharedMap? = null}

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

proc dirty_map(dir: Path, size: Int) -> Result[SharedMap, Error] {
  let pages = (size + PAGE - 1) / PAGE
  let bytes = (pages + 7) / 8
  let length = if bytes <= PAGE { PAGE } else { (bytes + PAGE - 1) / PAGE * PAGE }
  let path = fs.temp_sibling(dir / "dirty")?
  let file = fs.open_file(path, create: true)?
  path.remove()
  let resized = file.resize(length)
  if let Err(problem) = resized {
    if let Err(cleanup) = file.close() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  match fs.map_shared(file, length) {
    Ok(bits) => {
      file.close()
      Ok(bits)
    }
    Err(problem) => {
      if let Err(cleanup) = file.close() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
      Err(problem)
    }
  }
}

## Allocates zeroed RAM in an unnamed file below dir, at the given ranges.
export proc allocate_ranges(dir: Path, size: Int, placed: List[Range]) -> Result[Memory, Error] {
  let path = fs.temp_sibling(dir / "memory")?
  let file = fs.open_file(path, create: true)?
  path.remove()
  file.resize(size)
  let map = fs.map_shared(file, size)?
  file.close()
  match dirty_map(dir, size) {
    Ok(dirty) => Ok(Memory(map:, size:, ranges: placed, dirty:))
    Err(problem) => {
      if let Err(cleanup) = map.close() {
        return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem)
      }
      Err(problem)
    }
  }
}

## Allocates zeroed RAM in an unnamed file below dir, at the x86 memory map.
export proc allocate(dir: Path, size: Int) -> Result[Memory, Error] { allocate_ranges(dir, size, ranges(size)) }

## Releases the mappings of guest memory. The first failure is the cause and the
## message names every failed release.
export proc release(memory: Memory) -> Result[Unit, Error] {
  var cleanup: List[Error] = []
  if let Err(problem) = memory.map.close() { cleanup += [problem] }
  if let held = memory.dirty {
    if let Err(problem) = held.close() { cleanup += [problem] }
  }
  if cleanup.is_empty() { return Ok(()) }
  if cleanup.len() == 1 { return Err(cleanup[0]) }
  Err(errors.VmmError.Host(errors.combined(cleanup[0], cleanup[1..])), cause: cleanup[0])
}

## Copies bytes out of guest RAM.
export proc read(memory: Memory, address: Int, length: Int) -> Result[Bytes, Error] {
  memory.map.read_at(locate(memory.ranges, address, length)?, length)
}

## Records the pages covering a host offset as written by the monitor.
export proc mark(memory: Memory, offset: Int, length: Int) -> Result[Unit, Error] {
  guard let bits = memory.dirty else { return Ok(()) }
  if length <= 0 { return Ok(()) }
  if offset < 0 or offset > memory.size - length { return Err(errors.VmmError.Host("dirty pages outside guest memory")) }
  for page in range(offset / PAGE, (offset + length - 1) / PAGE + 1) {
    let index = page / 8
    let value = (bits.read_at(index, 1)?.byte_at(0)) ?? 0
    let mask = BIT[page % 8]
    if value.bit_and(mask) == 0 { bits.write_at(index, bytes.from_ints([value.bit_or(mask)])?)? }
  }
  Ok(())
}

## Returns the host page numbers the monitor wrote since the last call and clears them.
export proc take_dirty(memory: Memory) -> Result[List[Int], Error] {
  guard let bits = memory.dirty else { return Ok([]) }
  let pages = (memory.size + PAGE - 1) / PAGE
  let length = (pages + 7) / 8
  if length == 0 { return Ok([]) }
  let data = bits.read_at(0, length)?
  var found: List[Int] = []
  for index in range(length) {
    let value = data.byte_at(index) ?? 0
    if value == 0 { continue }
    for bit in range(8) {
      let page = index * 8 + bit
      if page < pages and value.bit_and(BIT[bit]) != 0 { found += [page] }
    }
  }
  bits.write_at(0, bytes.zero(length)?)?
  Ok(found)
}

## Copies bytes into guest RAM.
export proc write(memory: Memory, address: Int, data: Bytes) -> Result[Unit, Error] {
  let offset = locate(memory.ranges, address, data.len())?
  memory.map.write_at(offset, data)?
  mark(memory, offset, data.len())
}
