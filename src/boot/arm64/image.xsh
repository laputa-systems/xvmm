##! Loads an arm64 Linux Image: the 64-byte header with its magic, load offset,
##! size and endianness flags, then the image itself into guest RAM.

use boot.arm64.layout
use contracts.errors
use memory.guest

const HEADER = 64
const MAGIC_AT = 56
const MAGIC = 1683309121
const TEXT_OFFSET_AT = 8
const IMAGE_SIZE_AT = 16
const FLAGS_AT = 24
const LE = 1
const PAGE_MASK = 6
const ANYWHERE = 8
const KNOWN = LE + PAGE_MASK + ANYWHERE
const ALIGNMENT = 2097152
const CHUNK = 4194304

## What the header asks for: entry is where the first instruction goes, end the
## first byte past the image and its data in RAM.
export type Image = {entry: Int, end: Int}
## The parsed header fields.
export type Header = {text_offset: Int, image_size: Int, flags: Int}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"kernel image: {reason}") }

## Reads the header of an arm64 Linux Image.
export pure inspect(head: Bytes) -> Result[Header, Error] {
  return Err(invalid("truncated arm64 image header")) if head.len() < HEADER
  return Err(invalid("no arm64 image magic")) unless bytes.unpack_le(head, 4, offset: MAGIC_AT)? == MAGIC
  let flags = bytes.unpack_le(head, 8, offset: FLAGS_AT)?
  return Err(invalid("only a little-endian arm64 kernel boots here")) unless flags.bit_and(LE) != 0
  return Err(invalid(f"unknown image flags {flags}")) unless flags.bit_and(KNOWN) == flags.bit_and(KNOWN)
  return Err(invalid(f"unknown image flags {flags}")) if flags.bit_and(14) == 14 or (flags.bit_and(PAGE_MASK) == 6)
  let text_offset = bytes.unpack_le(head, 8, offset: TEXT_OFFSET_AT)?
  let image_size = bytes.unpack_le(head, 8, offset: IMAGE_SIZE_AT)?
  return Err(invalid("text offset out of range")) if text_offset < 0 or text_offset > ALIGNMENT
  return Err(invalid("image size out of range")) if image_size < 0 or image_size > layout.RAM_LIMIT
  Ok(Header(text_offset:, image_size:, flags:))
}

# Where an image of this size and text_offset goes: the kernel window of RAM.
## Where an image of this size and text_offset goes: the kernel window of RAM.
export pure placement(header: Header, file_size: Int, ram_size: Int) -> Result[Image, Error] {
  let load = (layout.KERNEL_LOAD + ALIGNMENT - 1) / ALIGNMENT * ALIGNMENT + header.text_offset
  let span = if header.image_size > file_size { header.image_size } else { file_size }
  return Err(invalid("image does not fit the kernel window")) if (load - layout.RAM_BASE) + span > layout.KERNEL_LIMIT or (load - layout.RAM_BASE) + span > ram_size
  Ok(Image(entry: load, end: load + span))
}

## Copies an arm64 Linux Image into RAM and returns where it was placed.
export proc load(file: FsFile, ram: guest.Memory) -> Result[Image, Error] {
  let size = file.size()?
  let head = file.read_at(0, HEADER)?
  return Err(invalid("truncated arm64 image header")) if head.len() < HEADER
  let header = inspect(head)?
  let placed = placement(header, size, ram.size)?
  var done = 0
  while done < size {
    let part = file.read_at(done, if size - done < CHUNK { size - done } else { CHUNK })?
    return Err(invalid("image shrank while loading")) if part.is_empty()
    guest.write(ram, placed.entry + done, part)?
    done += part.len()
  }
  Ok(placed)
}
