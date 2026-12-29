use boot.x86.image
use contracts.errors
use contracts.layout
use contracts.wire
use host.files
use memory.guest

proc image_file(entry: Bytes) -> Bytes {
  let head = bytes.concat([
    b"\x7fELF\x02\x01\x01\x00", bytes.zero(8)?, bytes.pack_le(2, 2)?, bytes.pack_le(62, 2)?, bytes.pack_le(1, 4)?,
    entry, bytes.pack_le(64, 8)?, bytes.zero(12)?, bytes.pack_le(64, 2)?, bytes.pack_le(56, 2)?, bytes.pack_le(1, 2)?, bytes.zero(6)?,
  ])
  let table = bytes.concat([
    bytes.pack_le(1, 4)?, bytes.pack_le(5, 4)?, bytes.pack_le(120, 8)?, bytes.pack_le(layout.KERNEL_MIN, 8)?,
    bytes.pack_le(layout.KERNEL_MIN, 8)?, bytes.pack_le(0, 8)?, bytes.pack_le(4096, 8)?, bytes.pack_le(4096, 8)?,
  ])
  assert head.len() == 64 and table.len() == 56
  bytes.concat([head, table])
}

# A Linux bzImage setup area of 4 sectors, its 64-bit entry flag and its code32_start.
proc bzimage_at(start: Int, flags: Int, payload: Bytes, init: Int) -> Result[Bytes, Error] {
  var image = bytes.zero(2560)?
  image = wire.put(image, 497, 4, 1)?
  image = wire.put(image, 510, 43605, 2)?
  image = wire.put(image, 514, 1400005704, 4)?
  image = wire.put(image, 518, 527, 2)?
  image = wire.put(image, 529, 1, 1)?
  image = wire.put(image, 532, start, 4)?
  image = wire.put(image, 566, flags, 2)?
  image = wire.put(image, 608, init, 4)?
  Ok(bytes.concat([image, payload]))
}

proc bzimage(flags: Int, payload: Bytes, init: Int) -> Result[Bytes, Error] {
  bzimage_at(layout.KERNEL_MIN, flags, payload, init)
}

let pvh = bytes.concat([
  bytes.pack_le(4, 4)?, bytes.pack_le(8, 4)?, bytes.pack_le(18, 4)?, b"Xen\x00",
  bytes.from_ints([0, 0, 0, 0, 0, 0, 0, 128])?,
])
assert pvh.len() == 24
assert image.pvh_entry(pvh) is Err(errors.VmmError.Invalid {..})
let small = bytes.concat([
  bytes.pack_le(4, 4)?, bytes.pack_le(4, 4)?, bytes.pack_le(18, 4)?, b"Xen\x00",
  bytes.pack_le(1234, 4)?,
])
assert small.len() == 20
assert image.pvh_entry(small)? == 1234

tempdir dir {
  let ram = guest.allocate(dir, 4194304)?
  defer ram.map.close()?
  let valid = dir / "valid"
  valid.write(image_file(bytes.pack_le(layout.KERNEL_MIN + 16, 8)?))
  let valid_file = files.open(valid)?
  defer valid_file.close()
  let loaded = image.load(valid_file, ram)?
  assert loaded.entry == layout.KERNEL_MIN + 16 and loaded.pvh_entry == null and loaded.setup == null
  let oversized = dir / "oversized"
  oversized.write(image_file(bytes.from_ints([0, 0, 0, 0, 0, 0, 0, 128])?))
  let oversized_file = files.open(oversized)?
  defer oversized_file.close()
  let oversized_refusal = image.load(oversized_file, ram)
  assert oversized_refusal is Err(errors.VmmError.Invalid {..})
  let payload = bytes.from_ints([17, 34, 51, 68, 85, 102, 119, 136])?
  let archive = dir / "bzimage"
  archive.write(bzimage(1, bytes.concat([payload, bytes.zero(1016)?]), 8192)?)
  let archive_file = files.open(archive)?
  defer archive_file.close()
  let booted = image.load(archive_file, ram)?
  assert booted.entry == layout.KERNEL_MIN + 512 and booted.pvh_entry == null and booted.end == layout.KERNEL_MIN + 8192
  assert (booted.setup ?? b"").len() == 123
  assert guest.read(ram, layout.KERNEL_MIN, 8)? == payload
  let stub = dir / "stub"
  stub.write(bzimage(1, bytes.zero(512)?, 0)?)
  let stub_file = files.open(stub)?
  defer stub_file.close()
  assert image.load(stub_file, ram) is Err(errors.VmmError.Invalid {..})
  let tiny = dir / "tiny"
  tiny.write(bzimage(1, payload, 0)?)
  let tiny_file = files.open(tiny)?
  defer tiny_file.close()
  assert image.load(tiny_file, ram) is Err(errors.VmmError.Invalid {..})
  let no64 = dir / "no64"
  no64.write(bzimage(0, bytes.concat([payload, bytes.zero(1016)?]), 0)?)
  let no64_file = files.open(no64)?
  defer no64_file.close()
  assert image.load(no64_file, ram) is Err(errors.VmmError.Invalid {..})
  # Guest RAM large enough that only the boot mapping bound refuses these images.
  let large = guest.allocate(dir, 2147483648)?
  defer large.map.close()?
  let high = dir / "high"
  high.write(bzimage(1, bytes.concat([payload, bytes.zero(1016)?]), 1073741824)?)
  let high_file = files.open(high)?
  defer high_file.close()
  assert image.load(high_file, large) is Err(errors.VmmError.Invalid {..})
  let above = dir / "above"
  above.write(bzimage_at(1073741824, 1, bytes.concat([payload, bytes.zero(1016)?]), 0)?)
  let above_file = files.open(above)?
  defer above_file.close()
  assert image.load(above_file, large) is Err(errors.VmmError.Invalid {..})
  let short = dir / "short"
  short.write(b"not a kernel")
  let short_file = files.open(short)?
  defer short_file.close()
  assert image.load(short_file, ram) is Err(errors.VmmError.Invalid {..})
}
print "kernel image entry controls passed"
