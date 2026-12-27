##! Linux guests: a pinned kernel with one program that reports what it sees.

use guest
use session

const KERNEL = "vmlinux-6.1.155"
const QUIET = "console=ttyS0 reboot=k panic=1 quiet loglevel=1"

type Entry = {name: Str, mode: Int, data: Bytes, major: Int = 0, minor: Int = 0}

pure field(value: Int) -> Result[Str] { Ok(bytes.pack_be(value, 4)?.hex()) }

pure padding(length: Int) -> Result[Bytes] { bytes.zero((4 - length % 4) % 4) }

pure record(index: Int, entry: Entry) -> Result[Bytes] {
  let name = bytes.concat([bytes.from_text(entry.name), b"\x00"])
  let numbers = [index, entry.mode, 0, 0, 1, 0, entry.data.len(), 0, 0, entry.major, entry.minor, name.len(), 0]
  let head = bytes.concat([b"070701", bytes.from_text([field(value)? for value in numbers].join("")), name])
  Ok(bytes.concat([head, padding(head.len())?, entry.data, padding(entry.data.len())?]))
}

## A cpio archive with the program as /init and a token file.
export pure initramfs(program: Bytes, token: Str) -> Result[Bytes, Error] {
  let entries = [
    Entry(name: "dev", mode: 0o40755, data: b""), Entry(name: "proc", mode: 0o40755, data: b""),
    Entry(name: "dev/console", mode: 0o20600, data: b"", major: 5, minor: 1),
    Entry(name: "init", mode: 0o100755, data: program), Entry(name: "token", mode: 0o100644, data: bytes.from_text(token)),
    Entry(name: "TRAILER!!!", mode: 0, data: b""),
  ]
  Ok(bytes.concat([record(index + 1, entries[index])? for index in range(entries.len())]))
}

## Puts the kernel and an initramfs into the case directory.
export proc prepare(kit: guest.Kit, token: Str) -> Result[Unit, Error] {
  (kit.files / KERNEL).copy(to: kit.dir / "kernel")
  (kit.dir / "initrd").write(initramfs((kit.files / "init").read_bytes()?, token)?)
}

## The lines the program printed.
export pure report(console: Str) -> Str {
  let lines = console.replace("\r", with: "").split("\n") |> where { .starts_with("guest: ") } |> collect
  lines.join("\n")
}

## Boots Linux with the actions and returns what the program printed.
export proc play(kit: guest.Kit, actions: Str, machine: guest.Machine, token = "none") -> Result[Str, Error] {
  prepare(kit, token)
  let running = guest.start(kit, {...machine, initrd: "initrd", arguments: f"{QUIET} {machine.arguments} xv={actions}"})?
  defer session.close(running)?
  let status = session.finished(running, 40000)?
  let shown = report(session.console(running)?)
  Ok(if status == null { f"{shown}\nstill running" } else { f"{shown}\nexit {status ?? 0}" })
}
