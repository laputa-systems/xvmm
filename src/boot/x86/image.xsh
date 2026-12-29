##! Loads a vmlinux-style ELF64 executable or a Linux bzImage into guest RAM.

use contracts.errors
use contracts.layout
use contracts.wire
use memory.guest

const LOAD = 1
const NOTE = 4
const PVH_NOTE = 18
const MAX_HEADERS = 64
const MAX_NOTES = 65536
# The Linux boot protocol's setup_header inside a bzImage and boot_params: 0x1f1.
const SETUP_HEADER = 497
const SETUP_HEADER_SIZE = 123
const SETUP_SECTS = 0
const BOOT_FLAG = 13
const HEADER_MAGIC = 17
const PROTOCOL_VERSION = 21
const LOADFLAGS = 32
const CODE32_START = 35
const XLOADFLAGS = 69
const INIT_SIZE = 111
const BOOT_FLAG_MAGIC = 43605
const HDRS_MAGIC = 1400005704
const LOADED_HIGH = 1
const PROTOCOL_HIGH = 512
const PROTOCOL_64 = 524
const XLF_KERNEL_64 = 1
const BZIMAGE_ENTRY = 512
# processor.write_tables identity-maps the first GiB for the 64-bit Linux entry.
const BOOT_MAP_END = 1073741824

## The entry point the image asks for. setup is the bzImage setup_header when
## the image is a bzImage, null for ELF.
export type Image = {entry: Int, pvh_entry: Int? = null, end: Int, setup: Bytes? = null}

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

proc copy(file: FsFile, ram: guest.Memory, offset: Int, address: Int, size: Int) -> Result[Unit, Error] {
  var done = 0
  while done < size {
    let part = file.read_at(offset + done, wire.least(size - done, 4194304))?
    return Err(invalid("image shrank while loading")) if part.is_empty()
    guest.write(ram, address + done, part)
    done += part.len()
  }
}

proc executable(file: FsFile, head: Bytes, size: Int, ram: guest.Memory) -> Result[Image, Error] {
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
      copy(file, ram, segment.offset, segment.address, segment.file_size)?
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

proc bzimage(file: FsFile, size: Int, ram: guest.Memory) -> Result[Image, Error] {
  let header = file.read_at(SETUP_HEADER, SETUP_HEADER_SIZE)?
  return Err(invalid("no ELF header or bzImage setup header")) unless header.len() == SETUP_HEADER_SIZE and bytes.unpack_le(header, 2, offset: BOOT_FLAG)? == BOOT_FLAG_MAGIC and bytes.unpack_le(header, 4, offset: HEADER_MAGIC)? == HDRS_MAGIC
  let version = bytes.unpack_le(header, 2, offset: PROTOCOL_VERSION)?
  return Err(invalid("boot protocol")) unless version >= PROTOCOL_HIGH and bytes.unpack_le(header, 1, offset: LOADFLAGS)?.bit_and(LOADED_HIGH) != 0
  return Err(invalid("bzImage without a 64-bit entry")) unless version >= PROTOCOL_64 and bytes.unpack_le(header, 2, offset: XLOADFLAGS)?.bit_and(XLF_KERNEL_64) != 0
  let sectors = bytes.unpack_le(header, 1, offset: SETUP_SECTS)?
  let counted = if sectors == 0 { 4 } else { sectors }
  let setup_size = (counted + 1) * 512
  return Err(invalid("truncated kernel")) unless size > setup_size + BZIMAGE_ENTRY
  let kernel_size = size - setup_size
  let address = bytes.unpack_le(header, 4, offset: CODE32_START)?
  return Err(invalid("kernel below the kernel area")) if address < layout.KERNEL_MIN
  let init_size = bytes.unpack_le(header, 4, offset: INIT_SIZE)?
  let span = wire.most(kernel_size, init_size)
  return Err(invalid("kernel above the boot mapping")) if address + span > BOOT_MAP_END
  let _ = guest.locate(ram.ranges, address, span)?
  copy(file, ram, setup_size, address, kernel_size)?
  Ok(Image(entry: address + BZIMAGE_ENTRY, pvh_entry: null, end: address + span, setup: header))
}

## Copies the loadable segments of an open image into RAM.
export proc load(file: FsFile, ram: guest.Memory) -> Result[Image, Error] {
  let size = file.size()?
  let head = file.read_at(0, 64)?
  if head.len() == 64 and head[0..7] == b"\x7fELF\x02\x01\x01" { return executable(file, head, size, ram) }
  bzimage(file, size, ram)
}
