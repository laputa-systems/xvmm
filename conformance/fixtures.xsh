##! Prepares the guest files of the cases: fixtures.xsh
##! Builds the guests in this tree, fetches the pinned files that have a source
##! and checks that the others were put there. It prints the directory.

use evidence

type Fixture = {url: Str?, size: Int, sha256: Str}

const FLAGS = [
  "-O1", "-Wall", "-Wextra", "-Werror", "-ffreestanding", "-nostdlib", "-static", "-s", "-fno-pie", "-no-pie", "-mgeneral-regs-only",
  "-fno-stack-protector", "-fno-asynchronous-unwind-tables", "-Wl,--build-id=none", "-Wl,-z,noexecstack",
]
const PROBE_FLAGS = ["-mno-red-zone", "-mcmodel=small", "-Wl,--no-warn-rwx-segments"]

proc verify(file: Path, fixture: Fixture) {
  fail f"{file} is not the pinned file" unless hash.sha256(file)?.hex() == fixture.sha256
}

proc obtain(files: Path, name: Str, fixture: Fixture) {
  let file = files / name
  if file.exists()? {
    verify(file, fixture)
    return
  }
  guard let url = fixture.url else { fail f"put {name} ({fixture.sha256}) into {files}" }
  let part = fs.temp_sibling(file)?
  defer part.remove(missing_ok: true)
  let _ = net.download({url: url, dest: part, fail_status: true, redirects: 0, connect_timeout: 10s, headers_timeout: 15s,
                        body_idle_timeout: 20s, max_body_bytes: fixture.size})?
  verify(part, fixture)
  part.rename(to: file, overwrite: false)
}

proc build(files: Path, guests: Path) {
  let layout = (guests / "probe.ld").read_text()?
  let entry = guests / "entry.S"
  let program = guests / "probe.c"
  let direct = [line for line in layout.lines() if ".note.pvh" not in line].join("\n").replace(" note PT_NOTE FLAGS(4);", with: "")
  for {name, script} in [{name: "pvh", script: layout}, {name: "linux", script: direct}] {
    let map = files / f"{name}.ld"
    map.write(script.replace("ENTRY_POINT", with: f"{name}_start"))
    defer map.remove()
    let output = files / f"probe-{name}"
    run gcc @FLAGS @PROBE_FLAGS -T $map $entry $program -o $output
  }
  let init = files / "init"
  let source = guests / "init.c"
  run gcc @FLAGS $source -o $init
  let arm64 = files / "probe-arm64"
  run applet.current_exe()? (guests / "probe-arm64.xsh") $arm64
  run applet.current_exe()? (guests / "initramfs-arm64.xsh") (files / "arm64-initramfs.cpio")
}

let home = process.script_path()?.resolve()?.parent()
let files = evidence.files(home)?
files.mkdir(parents: true)
print (files.display())
build(files.resolve()?, home / "guest")
let pins = json.decode((home / "fixtures.json").read_text()?)?.require(Map[Fixture])?
for {key, value} in pins { obtain(files.resolve()?, key, value) }
