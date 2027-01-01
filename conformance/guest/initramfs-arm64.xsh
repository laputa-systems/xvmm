##! Builds the arm64 BOOT-ARM initramfs: initramfs-arm64.xsh OUT [CLANG]. OUT is
##! a cpio newc archive holding /init, a static ELF64 executable made from
##! init-arm64.S that prints "xvmm init" on the console and powers the machine
##! off, and the /dev/console device it writes to. There is no linker here: the
##! assembled .text is wrapped in an ELF64 executable header at 0x400000. CLANG
##! defaults to clang and must accept --target=aarch64-none-elf.

const BASE = 4194304
const MAGIC = b"070701"
const TRAILER = "TRAILER!!!"

proc hex8(value: Int) -> Str {
  let digits = "0123456789ABCDEF"
  var out = ""
  var rest = value
  for _ in range(8) {
    let at = rest % 16
    out = f"{digits[at..at + 1]}{out}"
    rest = rest / 16
  }
  out
}

pure pad4(data: Bytes) -> Bytes {
  let rest = data.len() % 4
  bytes.concat([data, bytes.zero((4 - rest) % 4)?])
}

proc entry(name: Str, mode: Int, data: Bytes, ino: Int, dev_major: Int = 0, dev_minor: Int = 0) -> Result[Bytes, Error] {
  let label = bytes.concat([bytes.from_text(name), bytes.zero(1)?])
  let fields = [ino, mode, 0, 0, 1, 0, data.len(), 0, 0, dev_major, dev_minor, label.len(), 0]
  var header = MAGIC
  for value in fields { header = bytes.concat([header, bytes.from_text(hex8(value))]) }
  # The name padding aligns the data on a four-byte boundary of the archive.
  let named = bytes.concat([header, label])
  let rest = named.len() % 4
  Ok(bytes.concat([named, bytes.zero((4 - rest) % 4)?, pad4(data)]))
}

# The static ELF64 executable that wraps init-arm64.S's .text: the segment maps
# the file from BASE, so the entry is the first instruction past the 120-byte
# header and program header.
pure executable(code: Bytes) -> Result[Bytes, Error] {
  let size = 64 + 56 + code.len()
  let ident = bytes.from_ints([127, 69, 76, 70, 2, 1, 1, 0])?
  let header = bytes.concat([
    ident, bytes.zero(8)?,
    bytes.pack_le(2, 2)?, bytes.pack_le(183, 2)?, bytes.pack_le(1, 4)?,
    bytes.pack_le(BASE + 120, 8)?, bytes.pack_le(64, 8)?, bytes.pack_le(0, 8)?, bytes.pack_le(0, 4)?,
    bytes.pack_le(64, 2)?, bytes.pack_le(56, 2)?, bytes.pack_le(1, 2)?, bytes.pack_le(0, 2)?, bytes.pack_le(0, 2)?, bytes.pack_le(0, 2)?,
  ])
  let program = bytes.concat([
    bytes.pack_le(1, 4)?, bytes.pack_le(5, 4)?, bytes.pack_le(0, 8)?,
    bytes.pack_le(BASE, 8)?, bytes.pack_le(BASE, 8)?, bytes.pack_le(size, 8)?, bytes.pack_le(size, 8)?, bytes.pack_le(4096, 8)?,
  ])
  fail "header layout" unless header.len() == 64 and program.len() == 56
  Ok(bytes.concat([header, program, code]))
}

proc build(out: Path, clang: Str, home: Path) -> Result[Unit, Error] {
  let source = home / "init-arm64.S"
  tempdir temp {
    let object = temp / "init.o"
    run $clang --target=aarch64-none-elf -c $source -o $object
    let data = object.read_bytes()?
    let shoff = bytes.unpack_le(data, 8, offset: 40)?
    let shentsize = bytes.unpack_le(data, 2, offset: 58)?
    let shnum = bytes.unpack_le(data, 2, offset: 60)?
    let shstrndx = bytes.unpack_le(data, 2, offset: 62)?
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
      var end = start
      while end < names + names_size and data.byte_at(end) != 0 { end += 1 }
      if data[start..end] == b".text" { text = offset; text_size = size; found = true }
    }
    fail "init-arm64.S has no .text section" unless found
    let image = executable(data[text..text + text_size])?
    var archive = b""
    archive = bytes.concat([archive, entry("dev", 16877, b"", ino: 1)?])
    archive = bytes.concat([archive, entry("dev/console", 8576, b"", dev_major: 5, dev_minor: 1, ino: 2)?])
    archive = bytes.concat([archive, entry("init", 33261, image, ino: 3)?])
    archive = bytes.concat([archive, entry(TRAILER, 0, b"", ino: 4)?])
    out.write(archive)
  }
}

exit 2 unless args.len() in [1, 2]
let out = fp"{args[0]}"
let clang = if args.len() == 2 { args[1] } else { "clang" }
let home = process.script_path()?.resolve()?.parent()
build(out, clang, home)?
