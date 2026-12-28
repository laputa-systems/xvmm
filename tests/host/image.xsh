use boot.x86.image
use contracts.errors
use contracts.layout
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
  assert loaded.entry == layout.KERNEL_MIN + 16 and loaded.pvh_entry == null
  let oversized = dir / "oversized"
  oversized.write(image_file(bytes.from_ints([0, 0, 0, 0, 0, 0, 0, 128])?))
  let oversized_file = files.open(oversized)?
  defer oversized_file.close()
  let oversized_refusal = image.load(oversized_file, ram)
  assert oversized_refusal is Err(errors.VmmError.Invalid {..})
}
print "kernel image entry controls passed"
