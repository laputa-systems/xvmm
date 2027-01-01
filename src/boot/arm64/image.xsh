##! Loads an arm64 Linux Image: the 64-byte header with its magic, load offset,
##! size and flags (Documentation/arm64/booting.rst, v3.17 and later), then the
##! image itself into guest RAM.

use boot.arm64.layout
use contracts.errors
use memory.guest

const HEADER = 64
const MAGIC_AT = 56
const MAGIC = 1682788929
const TEXT_OFFSET_AT = 8
const IMAGE_SIZE_AT = 16
const FLAGS_AT = 24
const BE = 1
const PAGE_AT = 1
const PAGE_MASK = 6
const ANYWHERE = 8
const ALLOWED = 15
const ALIGNMENT = 2097152
const CHUNK = 4194304

## What the header asks for: entry is where the first instruction goes, end the
## first byte past the image and its data in RAM.
export type Image = {entry: Int, end: Int}
## The parsed header fields: flags is the raw flags word; page_size is the
## kernel's page granule in bytes (0 when the header leaves it unspecified);
## anywhere says the image may sit at any 2 MiB aligned base in RAM.
export type Header = {text_offset: Int, image_size: Int, flags: Int, page_size: Int, anywhere: Bool}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"kernel image: {reason}") }

## Reads the header of an arm64 Linux Image. Flag bit 0 is one for big-endian
## kernels, which this board does not boot; bits 1-2 hold the page size (0
## unspecified, 1 4 KiB, 2 16 KiB, 3 64 KiB) and bit 3 says the image may be
## placed anywhere in RAM; bits 4 to 63 are reserved.
export pure inspect(head: Bytes) -> Result[Header, Error] {
  return Err(invalid("truncated arm64 image header")) if head.len() < HEADER
  return Err(invalid("no arm64 image magic")) unless bytes.unpack_le(head, 4, offset: MAGIC_AT)? == MAGIC
  let flags = bytes.unpack_le(head, 8, offset: FLAGS_AT)?
  return Err(invalid(f"reserved image flags {flags}")) if flags < 0 or flags > ALLOWED
  return Err(invalid("a big-endian arm64 kernel does not boot here")) if flags.bit_and(BE) != 0
  let page = flags.bit_and(PAGE_MASK).word_shr(PAGE_AT)
  let page_size = if page == 1 { 4096 } else if page == 2 { 16384 } else if page == 3 { 65536 } else { 0 }
  let text_offset = bytes.unpack_le(head, 8, offset: TEXT_OFFSET_AT)?
  let image_size = bytes.unpack_le(head, 8, offset: IMAGE_SIZE_AT)?
  return Err(invalid("text offset out of range")) if text_offset < 0 or text_offset >= ALIGNMENT
  return Err(invalid("image size out of range")) if image_size < 0 or image_size > layout.RAM_LIMIT
  Ok(Header(text_offset:, image_size:, flags:, page_size:, anywhere: flags.bit_and(ANYWHERE) != 0))
}

## Where an image of this size goes: text_offset bytes from the kernel load
## address at the start of RAM past system memory, ending before the device
## tree's 2 MiB at the top of RAM.
export pure placement(header: Header, file_size: Int, ram_size: Int) -> Result[Image, Error] {
  let load = layout.KERNEL_LOAD + header.text_offset
  let span = if header.image_size > file_size { header.image_size } else { file_size }
  let reach = (load - layout.RAM_BASE) + span
  return Err(invalid("image does not fit the kernel window")) if reach > layout.KERNEL_END or reach > ram_size - layout.FDT_SIZE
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
