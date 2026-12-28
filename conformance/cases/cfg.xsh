##! The command line and the configuration file.

use disk
use guest
use probe
use session
use virtio

const MIB = 1048576

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

# How a run of the monitor alone ends, and whether it said anything.
proc command(kit: guest.Kit, words: List[Str]) -> Result[Str] {
  let running = session.open(kit.subject, kit.dir, guest.logged(words))?
  defer session.close(running)?
  let status = session.finished(running, 1500)?
  let said = f"{session.console(running)?}{session.errors(running)?}".trim() != ""
  let state = if status == null { "still running" } else if status in [0, 152, 153] { f"exit {status ?? 0}" } else { "refused" }
  Ok(f"{words.join(" ").replace("x".repeat(65)?, with: "<65>")}: {state}, output {said}")
}

proc commands(kit: guest.Kit, all: List[List[Str]]) -> Result[Str] {
  let lines = collect { for words in all { yield command(kit, words)? } }
  Ok(lines.join("\n"))
}

type Text = {name: Str, text: Str}

# How the monitor ends for each configuration file.
proc files(kit: guest.Kit, texts: List[Text], words: List[Str] = []) -> Result[Str] {
  guest.prepare(kit, [probe.say("ran")])
  let lines = collect { for {name, text} in [{name: "control", text: whole()}, @texts] { yield f"{name}: {guest.refusal(guest.from_file(kit, text, words:)?)?}" } }
  Ok(lines.join("\n"))
}

pure boot(rest = "") -> Str { f"\"boot-source\":{{\"kernel_image_path\":\"kernel\",\"boot_args\":\"console=ttyS0\"{rest}}}" }

pure machine(vcpus = 1, memory = 128, rest = "") -> Str { f"\"machine-config\":{{\"vcpu_count\":{vcpus},\"mem_size_mib\":{memory}{rest}}}" }

# A complete file; every broken file differs from it in one place.
pure whole(boot_part = "", machine_part = "", drives = "", rest = "") -> Str {
  let parts = [if boot_part == "" { boot() } else { boot_part }, if machine_part == "" { machine() } else { machine_part }, f"\"drives\":[{drives}]"]
  f"{{{parts.join(",")}{rest}}}"
}

pure drive(fields: Str) -> Str { f"{{\"is_root_device\":false,\"is_read_only\":true{fields}}}" }

proc api_socket(kit: guest.Kit) -> Result[Str] {
  let running = guest.serve(kit)?
  let first = session.play(running, [session.get("/version")])?
  let kind = (kit.dir / "api.sock").metadata()?.kind
  let second = {...kit, dir: kit.dir / "second"}
  second.dir.mkdir()
  let elsewhere = guest.serve(second)?
  let both = session.play(elsewhere, [session.get("/")])?
  session.close(elsewhere)
  session.close(running)
  # The socket that a killed monitor left is in the way of the next one.
  let again = command(kit, ["--api-sock", "api.sock"])?
  Ok([@first, f"kind {kind}", @both, again, command(kit, ["--api-sock", "absent/api.sock"])?].join("\n"))
}

proc identity(kit: guest.Kit) -> Result[Str] {
  let shown = collect {
    for id in ["a", "Guest-7", "x".repeat(64)?] {
      let running = guest.serve(kit, words: ["--id", id])?
      yield @session.play(running, [session.get("/")])?
      session.close(running)
    }
  }
  let refused = commands(kit, [["--api-sock", "one.sock", "--id", id] for id in ["", "a b", "a_b", "../a", "x".repeat(65)?]])?
  Ok([@shown, refused].join("\n"))
}

proc no_api(kit: guest.Kit) -> Result[Str] {
  let shown = guest.play(kit, [probe.say("ran")])?
  let socket = [entry.name for entry in fs.children(kit.dir)? if entry.name.ends_with(".sock") or entry.name.ends_with(".socket")]
  Ok(f"{shown}\nsockets {socket.len()}\n{command(kit, ["--no-api"])?}")
}

proc config_file(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.info(), probe.say("ready"), probe.serial_read(ms: 20000)])
  (kit.dir / "machine.json").write(whole(machine_part: machine(memory: 192)))
  let shown = guest.perform(guest.serve(kit, words: ["--config-file", "machine.json"])?, [
    session.Await("ready"), session.get("/"), session.get("/machine-config"), session.start(), session.Type("x"),
  ])?
  Ok(f"{shown}\n{commands(kit, [["--no-api", "--config-file", "absent"], ["--no-api", "--config-file", "."]])?}")
}

proc machines(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.info(), probe.start_cpu(1)])
  let shown = collect {
    for text in [machine(), machine(vcpus: 2, memory: 300), machine(rest: ",\"smt\":false,\"track_dirty_pages\":true"), machine(rest: ",\"smt\":true")] {
      yield guest.finish(guest.from_file(kit, whole(machine_part: text))?)?
    }
  }
  Ok(shown.join("\n"))
}

proc drives(kit: guest.Kit, read_only: Bool) -> Result[Str] {
  let data = guest.nonce(length: 8192)?
  (kit.dir / "disk").write(data)
  if read_only { (kit.dir / "disk").chmod(0o400) }
  let fresh = guest.nonce(length: 512)?
  let shown = guest.play(kit, [
    probe.info(), virtio.put(0, 20, 0), virtio.get(0, 16), probe.copy(at(0), fresh), @virtio.start(0), @disk.all([
      disk.Request(kind: disk.WRITE, sector: 2), disk.Request(kind: disk.READ, sector: 3, address: at(1)),
    ])?, probe.match_bytes(at(1), data[1536..2048]),
  ], machine: guest.Machine(disks: [guest.Disk(read_only:, root: true)]))?
  let expected = if read_only { data } else { bytes.concat([data[..1024], fresh, data[1536..]]) }
  Ok(f"{shown}\nfile as expected {(kit.dir / "disk").read_bytes()? == expected}")
}

proc oversized(kit: guest.Kit) -> Result[Str] {
  let padding = " ".repeat(60000)?
  let body = f"{padding}{guest.machine_body(guest.Machine())}"
  let normal = guest.perform(guest.serve(kit)?, [
    session.put("/machine-config", body), session.put("/machine-config", body[30000..]), session.get("/machine-config"),
  ], ms: 100)?
  let small = guest.perform(guest.serve(kit, words: ["--http-api-max-payload-size", "100"])?, [
    session.put("/machine-config", guest.machine_body(guest.Machine())), session.put("/machine-config", f"{body[59900..]}"), session.get("/version"),
  ], ms: 100)?
  Ok(f"{normal}\n{small}")
}

proc wrong_state(kit: guest.Kit) -> Result[Str] {
  (kit.dir / "disk").write(bytes.zero(4096)?)
  guest.prepare(kit, [probe.say("ready"), probe.serial_read(ms: 20000)])
  let one = guest.Machine()
  guest.perform(guest.serve(kit)?, [
    guest.suspend(), guest.proceed(), guest.snapshot(), session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"disk\"}"),
    @guest.configure(one)?, session.start(), session.Await("ready"), session.put("/machine-config", guest.machine_body(one)),
    session.change("/machine-config", "{\"vcpu_count\":2}"), session.put("/boot-source", guest.boot_body(one)?), session.put("/drives/disk", guest.drive_body(guest.Disk())?),
    session.put("/vsock", "{\"guest_cid\":3,\"uds_path\":\"v.sock\"}"), session.put("/logger", "{\"level\":\"Info\"}"), guest.restore(), session.get("/machine-config"), session.Type("x"),
  ])
}

proc limits(kit: guest.Kit) -> Result[Str] {
  (kit.dir / "disk").write(bytes.zero(4096)?)
  let many = guest.play(kit, [virtio.get(0, 8), virtio.get(6, 8), virtio.get(7, 8)], machine: guest.Machine(disks: [guest.Disk(id: f"d{index}") for index in range(7)]))?
  let disks = [guest.drive_body(guest.Disk(id: f"d{index}"))? for index in range(200)].join(",")
  let refused = files(kit, [
    {name: "4096 processors", text: whole(machine_part: machine(vcpus: 4096))}, {name: "no processor", text: whole(machine_part: machine(vcpus: 0))},
    {name: "no memory", text: whole(machine_part: machine(memory: 0))}, {name: "negative memory", text: whole(machine_part: machine(memory: -1))},
    {name: "impossible memory", text: whole(machine_part: machine(memory: 17592186044416))}, {name: "200 disks", text: whole(drives: disks)},
  ])?
  Ok(f"{many}\n{refused}")
}

proc updates(kit: guest.Kit) -> Result[Str] {
  for name in ["disk", "other"] { (kit.dir / name).write(bytes.zero(if name == "disk" { 4096 } else { 8192 })?) }
  guest.prepare(kit, [probe.info(), virtio.get(0, 256), virtio.get(1, 8), probe.start_cpu(1)])
  guest.perform(guest.serve(kit)?, [
    @guest.configure({...disk.machine(), memory: 64})?, session.put("/drives/disk", guest.drive_body(guest.Disk(file: "other"))?),
    session.change("/machine-config", "{\"mem_size_mib\":96}"), session.change("/machine-config", "{\"vcpu_count\":2}"), session.change("/machine-config", "{}"),
    session.get("/machine-config"), session.put("/boot-source", guest.boot_body(guest.Machine(arguments: "console=ttyS0 again"))?), session.start(),
  ])
}

type Log = {name: Str, words: List[Str], steps: List[session.Step]}

# Where the monitor's own messages go. The messages themselves are free.
proc logs(kit: guest.Kit, runs: List[Log]) -> Result[Str] {
  guest.prepare(kit, [probe.say("ready"), probe.serial_read(ms: 20000)])
  let lines = collect {
    for {name, words, steps} in runs {
      (kit.dir / "log").write("")
      let running = guest.serve(kit, words:)?
      let shown = guest.perform(running, [@steps, @guest.configure(guest.Machine())?, session.start(), session.Await("ready"), session.start(), session.Type("x")])?
      yield f"{name}\n{shown}\nlog {if (kit.dir / "log").read_text()? == "" { "empty" } else { "written" }}"
    }
  }
  Ok(lines.join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "api-sock" => api_socket(kit)
    "id" => identity(kit)
    "no-api" => no_api(kit)
    "config-file" => config_file(kit)
    "version" => commands(kit, [["--version"], ["--version", "--no-api"], ["--versions"], ["--help"]])
    "machine" => machines(kit)
    "boot" => {
      guest.prepare(kit, [probe.info()])
      (kit.dir / "disk0").write(guest.nonce(length: 100)?)
      (kit.dir / "zeros").write(bytes.zero(4099)?)
      let shown = guest.finish(guest.from_file(kit, whole(boot_part: boot(rest: ",\"initrd_path\":\"zeros\"")))?)?
      # Without arguments there is no console either.
      let bare = guest.finish(guest.from_file(kit, whole(boot_part: "\"boot-source\":{\"kernel_image_path\":\"kernel\"}"))?)?
      Ok(f"{shown}\n{bare}")
    }
    "drive-ro" => drives(kit, true)
    "drive-rw" => drives(kit, false)
    "invalid" => files(kit, [
      {name: "empty", text: ""}, {name: "not JSON", text: "kernel=kernel"}, {name: "cut", text: whole()[..-1]}, {name: "list", text: "[]"},
      {name: "trailing", text: f"{whole()} x"}, {name: "text for number", text: whole(machine_part: "\"machine-config\":{\"vcpu_count\":\"1\",\"mem_size_mib\":128}")},
      {name: "fraction", text: whole(machine_part: "\"machine-config\":{\"vcpu_count\":1.5,\"mem_size_mib\":128}")}, {name: "null section", text: whole(boot_part: "\"boot-source\":null")},
      {name: "drive list", text: f"{{{boot()},{machine()},\"drives\":{{}}}}"}, {name: "NUL", text: f"{whole()}\0"},
    ])
    "duplicate" => files(kit, [
      {name: "section", text: whole(rest: f",{machine()}")}, {name: "field", text: whole(machine_part: machine(rest: ",\"vcpu_count\":1"))},
      {name: "drive", text: whole(drives: [drive(",\"drive_id\":\"a\",\"path_on_host\":\"kernel\"") for _ in range(2)].join(","))},
      {name: "root", text: whole(drives: [f"{{\"is_root_device\":true,\"is_read_only\":true,\"path_on_host\":\"kernel\",\"drive_id\":\"{id}\"}}" for id in ["a", "b"]].join(","))},
    ])
    "oversized" => oversized(kit)
    "unknown" => Ok([files(kit, [
      {name: "machine field", text: whole(machine_part: machine(rest: ",\"extra\":1"))},
      {name: "boot field", text: whole(boot_part: boot(rest: ",\"extra\":1"))}, {name: "drive", text: whole(drives: drive(",\"drive_id\":\"a\",\"path_on_host\":\"kernel\""))},
      {name: "drive field", text: whole(drives: drive(",\"drive_id\":\"a\",\"path_on_host\":\"kernel\",\"extra\":1"))},
    ])?, commands(kit, [["--unknown"], ["word"], ["--api-sock"], ["-x"]])?].join("\n"))
    "wrong-state" => wrong_state(kit)
    "limits" => limits(kit)
    "update" => updates(kit)
    "missing" => Ok([files(kit, [
      {name: "everything", text: "{}"}, {name: "boot source", text: f"{{{machine()},\"drives\":[]}}"}, {name: "machine", text: f"{{{boot()},\"drives\":[]}}"},
      {name: "drives", text: f"{{{boot()},{machine()}}}"}, {name: "kernel path", text: whole(boot_part: "\"boot-source\":{}")},
      {name: "processors", text: whole(machine_part: "\"machine-config\":{\"mem_size_mib\":128}")}, {name: "memory", text: whole(machine_part: "\"machine-config\":{\"vcpu_count\":1}")},
      {name: "drive ID", text: whole(drives: drive(",\"path_on_host\":\"kernel\""))}, {name: "drive path", text: whole(drives: drive(",\"drive_id\":\"a\""))},
    ])?, commands(kit, [[], ["--config-file"]])?].join("\n"))
    "logging" => logs(kit, [
      {name: "file", words: ["--log-path", "log", "--level", "Info"], steps: []},
      {name: "request", words: [], steps: [session.put("/logger", "{\"log_path\":\"log\",\"level\":\"Info\",\"show_level\":true,\"show_log_origin\":true}")]},
      {name: "bad request", words: [], steps: [session.put("/logger", "{\"log_path\":\"absent/log\"}"), session.put("/logger", "{\"level\":\"Loud\"}"), session.put("/logger", "{\"extra\":1}")]},
    ])
    "log-path" => {
      let shown = logs(kit, [{name: "file", words: ["--log-path", "log", "--level", "Debug"], steps: []}])?
      (kit.dir / "log").write("earlier\n")
      let _ = guest.perform(guest.serve(kit, words: ["--log-path", "log", "--level", "Info"])?, [session.get("/")], ms: 0)?
      Ok([shown, f"earlier log kept {(kit.dir / "log").read_text()?.starts_with("earlier\n")}", commands(kit, [["--api-sock", "one.sock", "--log-path", "absent/log"]])?].join("\n"))
    }
    "warning-level" => Ok([
      logs(kit, [{name: "quiet", words: ["--log-path", "log", "--level", "Off"], steps: []}, {name: "warning", words: ["--log-path", "log", "--level", "Warning"], steps: []}])?,
      commands(kit, [["--api-sock", "one.sock", "--level", "Loud"], ["--api-sock", "two.sock", "--level"]])?,
    ].join("\n"))
    "enable-pci" => guest.play(kit, [
      probe.port_out(3320, 2147483648, width: 4), probe.port_in(3324, width: 4), probe.read(4005560320), probe.info(),
    ], machine: guest.Machine(pci: true))
    else => fail f"no case CFG/{name}"
  }
}