##! Loads a vmlinux-style ELF64 executable into guest RAM.

use contracts.errors
use contracts.layout
use contracts.wire
use memory.guest

const LOAD = 1
const NOTE = 4
const PVH_NOTE = 18
const MAX_HEADERS = 64
const MAX_NOTES = 65536

## The entry point the image asks for.
export type Image = {entry: Int, pvh_entry: Int? = null, end: Int}

type Segment = {kind: Int, offset: Int, address: Int, file_size: Int, memory_size: Int}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"kernel image: {reason}") }

pure segments(head: Bytes, table: Bytes, count: Int) -> Result[List[Segment]] {
  var found: List[Segment] = []
  for index in range(count) {
    let at = index * 56
    let numbers = [bytes.unpack_le(table, 8, offset: at + field)? for field in [8, 24, 32, 40]]
    return Err(invalid("negative program header")) if numbers |> any { . < 0 }
    found += [Segment(kind: bytes.unpack_le(table, 4, offset: at)?, offset: numbers[0], address: numbers[1],
                      file_size: numbers[2], memory_size: numbers[3])]
  }
  Ok(found)
}

## The 32-bit entry point of a Xen PHYS32_ENTRY note, if the notes hold one.
export pure pvh_entry(notes: Bytes) -> Result[Int?, Error] {
  var at = 0
  while at + 12 <= notes.len() {
    let name_size = bytes.unpack_le(notes, 4, offset: at)?
    let value_size = bytes.unpack_le(notes, 4, offset: at + 4)?
    let value_at = at + 12 + (name_size + 3) / 4 * 4
    let next = value_at + (value_size + 3) / 4 * 4
    return Err(invalid("truncated note")) if value_at + value_size > notes.len()
    if bytes.unpack_le(notes, 4, offset: at + 8)? == PVH_NOTE and notes[at + 12..at + 12 + name_size] == b"Xen\x00" {
      return Err(invalid("PVH entry size")) unless value_size in [4, 8]
      let entry = bytes.unpack_le(notes, value_size, offset: value_at)?
      return Err(invalid("PVH entry point")) if entry < 0
      return Ok(entry)
    }
    at = next
  }
  Ok(null)
}

## Copies the loadable segments of an open image into RAM.
export proc load(file: FsFile, ram: guest.Memory) -> Result[Image, Error] {
  let size = file.size()?
  let head = file.read_at(0, 64)?
  return Err(invalid("no ELF header")) unless head.len() == 64 and head[0..7] == b"\x7fELF\x02\x01\x01"
  let table_at = bytes.unpack_le(head, 8, offset: 32)?
  let count = bytes.unpack_le(head, 2, offset: 56)?
  return Err(invalid("program headers")) unless bytes.unpack_le(head, 2, offset: 54)? == 56 and count > 0 and count <= MAX_HEADERS and table_at >= 64
  let table = file.read_at(table_at, 56 * count)?
  return Err(invalid("truncated program headers")) unless table.len() == 56 * count
  var end = 0
  var pvh: Int? = null
  for segment in segments(head, table, count)? {
    return Err(invalid("truncated segment")) if segment.file_size > size or segment.offset > size - segment.file_size
    if segment.kind == LOAD {
      return Err(invalid("segment size")) if segment.file_size > segment.memory_size
      return Err(invalid("segment below the kernel area")) if segment.address < layout.KERNEL_MIN
      let _ = guest.locate(ram.ranges, segment.address, segment.memory_size)?
      var done = 0
      while done < segment.file_size {
        let part = file.read_at(segment.offset + done, wire.least(segment.file_size - done, 4194304))?
        return Err(invalid("image shrank while loading")) if part.is_empty()
        guest.write(ram, segment.address + done, part)
        done += part.len()
      }
      end = wire.most(end, segment.address + segment.memory_size)
    } else if segment.kind == NOTE and segment.file_size <= MAX_NOTES {
      if let address = pvh_entry(file.read_at(segment.offset, segment.file_size)?)? { pvh = address }
    }
  }
  return Err(invalid("no loadable segment")) if end == 0
  let entry = bytes.unpack_le(head, 8, offset: 24)?
  return Err(invalid("entry point")) if entry < 0
  Ok(Image(entry:, pvh_entry: pvh, end:))
}
