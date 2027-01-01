##! The AArch64 boot structures: the device tree encoder and the Linux Image
##! header.

use boot.arm64.board
use boot.arm64.dtb
use boot.arm64.image
use boot.arm64.layout
use contracts.errors
use host.files
use memory.guest

let tree = [
  dtb.Open(""),
  dtb.Field({name: "#address-cells", value: dtb.cells([2])?}),
  dtb.Field({name: "#size-cells", value: dtb.cells([2])?}),
  dtb.Field({name: "compatible", value: dtb.texts(["xvmm,virt"])?}),
  dtb.Open("memory@40000000"),
  dtb.Field({name: "device_type", value: dtb.text("memory")?}),
  dtb.Field({name: "reg", value: dtb.cells([0, layout.RAM_BASE, 0, 134217728])?}),
  dtb.Close,
  dtb.Open("cpus"),
  dtb.Field({name: "#address-cells", value: dtb.cells([1])?}),
  dtb.Field({name: "#size-cells", value: dtb.cells([0])?}),
  dtb.Field({name: "timebase-frequency", value: dtb.cells([layout.TIMEBASE])?}),
  dtb.Open("cpu@0"),
  dtb.Field({name: "device_type", value: dtb.text("cpu")?}),
  dtb.Field({name: "reg", value: dtb.cells([0])?}),
  dtb.Field({name: "compatible", value: dtb.texts(["arm,armv8"])?}),
  dtb.Close,
  dtb.Close,
  dtb.Close,
]
let encoded = dtb.encode(tree)?
assert bytes.unpack_be(encoded, 4, offset: 0)? == 3490578157
assert bytes.unpack_be(encoded, 4, offset: 4)? == encoded.len()
assert bytes.unpack_be(encoded, 4, offset: 20)? == 17
assert bytes.unpack_be(encoded, 4, offset: 24)? == 16
assert bytes.unpack_be(encoded, 4, offset: 28)? == 0
let structure_at = bytes.unpack_be(encoded, 4, offset: 8)?
let strings_at = bytes.unpack_be(encoded, 4, offset: 12)?
let strings_size = bytes.unpack_be(encoded, 4, offset: 32)?
let structure_size = bytes.unpack_be(encoded, 4, offset: 36)?
assert structure_at + structure_size == strings_at and strings_at + strings_size == encoded.len()
assert bytes.unpack_be(encoded, 4, offset: structure_at)? == 1
assert bytes.unpack_be(encoded, 4, offset: structure_at + structure_size - 4)? == 9
assert (bytes.unpack_be(encoded, 4, offset: 16)?) == 40

# A bad tree: an unclosed node, a property outside one, an empty list.
assert dtb.encode([dtb.Open("")]) is Err(errors.VmmError.Invalid {..})
assert dtb.encode([dtb.Field({name: "x", value: b""})]) is Err(errors.VmmError.Invalid {..})
assert dtb.encode([]) is Err(errors.VmmError.Invalid {..})
assert dtb.encode([dtb.Close]) is Err(errors.VmmError.Invalid {..})

# The arm64 Linux Image header: magic at 56, text_offset at 8, size at 16, flags at 24.
proc header(flags: Int, offset: Int, size: Int, magic: Int) -> Result[Bytes, Error] {
  var data = bytes.zero(64)?
  data = bytes.with_le(data, 1824, 4, offset: 0) ?? data
  data = bytes.with_le(data, offset, 8, offset: 8) ?? data
  data = bytes.with_le(data, size, 8, offset: 16) ?? data
  data = bytes.with_le(data, flags, 8, offset: 24) ?? data
  data = bytes.with_le(data, magic, 4, offset: 56) ?? data
  Ok(data)
}

# Flags: bit 0 big-endian, bits 1-2 page size, bit 3 placement anywhere. A real
# Firecracker CI kernel (6.1.155 aarch64) carries 0xa: little-endian, 4 KiB, anywhere.
let parsed = image.inspect(header(10, 0, 4096, 1682788929)?)?
assert parsed.text_offset == 0 and parsed.image_size == 4096 and parsed.flags == 10
assert parsed.page_size == 4096 and parsed.anywhere == true
let plain = image.inspect(header(0, 0, 4096, 1682788929)?)?
assert plain.page_size == 0 and plain.anywhere == false
let sixteen = image.inspect(header(4, 0, 4096, 1682788929)?)?
assert sixteen.page_size == 16384 and sixteen.anywhere == false
let sixtyfour = image.inspect(header(6, 0, 4096, 1682788929)?)?
assert sixtyfour.page_size == 65536
assert image.inspect(header(1, 0, 0, 1682788929)?) is Err(errors.VmmError.Invalid {..})
assert image.inspect(header(16, 0, 0, 1682788929)?) is Err(errors.VmmError.Invalid {..})
assert image.inspect(header(10, 0, 0, 0)?) is Err(errors.VmmError.Invalid {..})
assert image.inspect(bytes.zero(40)?) is Err(errors.VmmError.Invalid {..})
let placed = image.placement(parsed, 4096, 134217728)?
assert placed.entry == layout.KERNEL_LOAD and placed.entry == 2149580800 and placed.end == placed.entry + 4096
let shifted = image.placement(image.inspect(header(10, 4096, 0, 1682788929)?)?, 4096, 134217728)?
assert shifted.entry == placed.entry + 4096
assert image.placement(image.inspect(header(10, 0, 134217729, 1682788929)?)?, 4096, 134217728) is Err(errors.VmmError.Invalid {..})
assert image.inspect(header(10, 2097152, 4096, 1682788929)?) is Err(errors.VmmError.Invalid {..})
# An image that would run into the device tree's 2 MiB at the top of RAM is refused.
assert image.placement(image.inspect(header(10, 0, 134217728, 1682788929)?)?, 4096, 134217728) is Err(errors.VmmError.Invalid {..})

tempdir dir {
  let ram = layout.memory(dir, 134217728)?
  defer guest.release(ram)?
  let good = dir / "Image"
  good.write(bytes.concat([header(10, 0, 4096, 1682788929)?, bytes.from_ints([170, 187, 204, 221])?]))
  let handle = files.open(good)?
  defer handle.close()
  let loaded = image.load(handle, ram)?
  assert loaded.entry == placed.entry and loaded.end == placed.entry + 4096
  assert guest.read(ram, placed.entry, 4)? == bytes.from_ints([32, 7, 0, 0])?
  assert guest.read(ram, placed.entry + 64, 4)? == bytes.from_ints([170, 187, 204, 221])?
  let bad = dir / "bad"
  bad.write(bytes.zero(64)?)
  let bad_handle = files.open(bad)?
  defer bad_handle.close()
  assert image.load(bad_handle, ram) is Err(errors.VmmError.Invalid {..})
  let tiny = dir / "tiny"
  tiny.write(bytes.zero(32)?)
  let tiny_handle = files.open(tiny)?
  defer tiny_handle.close()
  assert image.load(tiny_handle, ram) is Err(errors.VmmError.Invalid {..})
}
let board_tree = board.encode(2, 134217728, "console=ttyAMA0", 134000000, 1048576)?
assert bytes.unpack_be(board_tree, 4, offset: 0)? == 3490578157
let without = board.encode(1, 16777216, "")?
assert without.len() < board_tree.len()
assert board.encode(0, 134217728, "") is Err(errors.VmmError.Invalid {..})
assert board.encode(65, 134217728, "") is Err(errors.VmmError.Invalid {..})
assert board.encode(1, 4194304, "") is Err(errors.VmmError.Invalid {..})
assert board.encode(1, 2147483648, "") is Err(errors.VmmError.Invalid {..})
# The board's layout mirrors Firecracker's arm64 board.
assert layout.GIC_DIST == 1073676288 and layout.redist_address() == 1040121856 and layout.redist_address() + layout.GIC_REDIST_REGION == layout.GIC_DIST
assert layout.fdt_address(134217728) == 2147483648 + 134217728 - 2097152
# The virtio-mmio window matches the x86 device window; its SPIs start at 2.
assert layout.virtio_address(0) == 3221229568 and layout.virtio_address(1) == 3221229568 + 4096
assert layout.virtio_intid(0) == 34 and layout.virtio_intid(1) == 35
let bare_tree = board.encode(1, 134217728, "")
let attached_tree = board.encode(1, 134217728, "", devices: 2)
assert bare_tree is Ok(_) and attached_tree is Ok(_) and attached_tree?.len() > bare_tree?.len()
print "arm64 boot controls passed"
