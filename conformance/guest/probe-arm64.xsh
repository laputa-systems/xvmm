##! Assembles the AArch64 probe guest: probe-arm64.xsh OUT [CLANG]. OUT receives
##! the flat arm64 Image from the .text section of probe-arm64.S, whose script
##! block sits at image offset 0x8000 and whose image_size field is set to the
##! real size. CLANG defaults to clang and must accept --target=aarch64-none-elf.

const SCRIPT_AT = 32768
const MAGIC = "XVMM-PROBE-ARM64"
const SIZE = 32768 + 16 + 8 + 8 + 2048 * 32 + 131072

proc build(out: Path, clang: Str, home: Path) -> Result[Unit, Error] {
  let source = home / "probe-arm64.S"
  tempdir temp {
    let object = temp / "probe.o"
    run $clang --target=aarch64-none-elf -c $source -o $object
    let data = object.read_bytes()?
    fail "not an ELF64 little-endian relocatable" unless data.len() >= 64 and data[..4] == b"\x7fELF" and data.byte_at(4) == 2 and data.byte_at(5) == 1
    let shoff = bytes.unpack_le(data, 8, offset: 40)?
    let shentsize = bytes.unpack_le(data, 2, offset: 58)?
    let shnum = bytes.unpack_le(data, 2, offset: 60)?
    let shstrndx = bytes.unpack_le(data, 2, offset: 62)?
    fail "bad section table" unless shentsize >= 64 and shnum > 0 and shstrndx < shnum
    let table = shstrndx * shentsize
    let names = bytes.unpack_le(data, 8, offset: shoff + table + 24)?
    let names_size = bytes.unpack_le(data, 8, offset: shoff + table + 32)?
    var text = 0
    var text_size = 0
    var found = false
    for index in range(shnum) {
      let at = shoff + index * shentsize
      let name = bytes.unpack_le(data, 4, offset: at)?
      let offset = bytes.unpack_le(data, 8, offset: at + 24)?
      let size = bytes.unpack_le(data, 8, offset: at + 32)?
      let start = names + name
      fail "unreadable section name" unless start >= names and start < names + names_size
      var end = start
      while end < names + names_size and data.byte_at(end) != 0 { end += 1 }
      if data[start..end] == b".text" { text = offset; text_size = size; found = true }
    }
    fail "probe-arm64.S has no .text section" unless found
    fail f"unexpected image size {text_size}, expected {SIZE}" unless text_size == SIZE
    var image = data[text..text + text_size]
    fail "script block is missing its magic" unless image[SCRIPT_AT..SCRIPT_AT + 16] == bytes.from_text(MAGIC)
    image = bytes.with_le(image, text_size, 8, offset: 16) ?? image
    out.write(image)
  }
}

exit 2 unless args.len() in [1, 2]
let out = fp"{args[0]}"
let clang = if args.len() == 2 { args[1] } else { "clang" }
let home = process.script_path()?.resolve()?.parent()
build(out, clang, home)?
