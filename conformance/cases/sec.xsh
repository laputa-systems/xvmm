##! What a monitor may do and reach.

use bus
use capture
use disk
use guest
use probe
use session
use task_status
use unit
use virtio

const SIGSYS = 159
const JAIL = "/subject/src/security/jail.xsh"

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

proc filled(kit: guest.Kit, name = "disk") -> Result[Bytes] {
  let data = guest.nonce(length: 32768)?
  (kit.dir / name).write(data)
  Ok(data)
}

pure waiting() -> List[probe.Op] { [probe.say("waiting"), probe.serial_read(ms: 60000)] }

proc started(kit: guest.Kit, machine: guest.Machine, allowance: session.Allowance = {kvm: true, network: false}) -> Result[session.Session] {
  let running = guest.start(kit, machine, allowance:)?
  if ! session.printed(running, "waiting")? {
    let errors = session.errors(running)?
    session.close(running)
    fail f"the guest did not start: {errors.trim()}"
  }
  Ok(running)
}

pure distinct(values: List[Str]) -> Str {
  let sorted = values |> sort |> collect
  [sorted[index] for index in range(sorted.len()) if index == 0 or sorted[index] != sorted[index - 1]].join(" ")
}

# The values that every thread of the monitor has for a field of its status.
proc field(running: session.Session, name: Str) -> Result[Str] {
  var values: List[Str] = []
  for thread in fs.children(fp"/proc/{session.monitor(running)?}/task")? {
    guard let value = task_status.value((thread.path / "status").read_text()?, name) else {
      fail f"missing or invalid {name} for {thread.path}"
    }
    values += [value]
  }
  fail "no monitor threads" if values.is_empty()
  Ok(f"{name} {distinct(values)}")
}

proc fields(running: session.Session, names: List[Str]) -> Result[List[Str]] { Ok([field(running, name)? for name in names]) }

proc nonroot(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  let running = started(kit, guest.Machine(vcpus: 2))?
  let shown = fields(running, ["CapInh", "CapPrm", "CapEff", "CapAmb"])?
  let user = field(running, "Uid")?
  let rest = guest.perform(running, [session.Type("x")])?
  Ok([@shown, f"root {"Uid 0" in user}", rest].join("\n"))
}

proc no_new_privileges(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  (kit.dir / "machine.json").write(guest.configuration(guest.Machine(vcpus: 2))?)
  let running = session.bare(kit.subject, kit.dir, ["--no-api", "--config-file", "machine.json", @guest.logged([])])?
  if ! session.printed(running, "waiting")? {
    let errors = session.errors(running)?
    session.close(running)
    fail f"the guest did not start: {errors.trim()}"
  }
  let shown = field(running, "NoNewPrivs")?
  Ok([shown, guest.perform(running, [session.Type("x")])?].join("\n"))
}

proc thread_filter(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  let running = guest.serve(kit)?
  let lines = session.play(running, [@guest.configure(guest.Machine(vcpus: 2))?, session.start(), session.Await("waiting")])?
  let threads = fs.children(fp"/proc/{session.monitor(running)?}/task")? |> collect
  let shown = [field(running, "Seccomp")?, f"a thread for each processor {threads.len() > 2}"]
  Ok([@lines, @shown, guest.perform(running, [session.Type("x")])?].join("\n"))
}

# Everything a machine does after its start still works behind the filter.
proc allowed(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let other = filled(kit, name: "copy")?
  let grant = {kvm: true, network: true}
  let machine = guest.Machine(vcpus: 2, disks: [guest.Disk(cache: "Writeback")], tap: "tap0", vsock: true, dirty: true)
  let running = capture.begin(kit, [
    probe.start_cpu(1), @virtio.start(0, features: 512), @virtio.start(1, queues: 2, first: 1), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), data[..512]),
    @disk.perform(0, 2, disk.Request(kind: disk.WRITE, sector: 1))?, @disk.perform(0, 3, disk.Request(kind: disk.FLUSH))?, probe.run_cpu(1, at(3), 1000), probe.irq_wait(),
    @capture.point(), @disk.perform(0, 4, disk.Request(kind: disk.READ, sector: 2, address: at(1)))?, probe.match_bytes(at(1), other[1024..1536]), probe.run_cpu(1, at(4), 1000),
  ], machine:, allowance: grant)?
  let lines = session.play(running, [
    session.get("/"), session.get("/version"), session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"copy\"}"), guest.suspend(), guest.snapshot(), guest.snapshot(kind: "Diff", state: "state2", memory: "memory2"),
  ])?
  let filter = field(running, "Seccomp")?
  let first = guest.perform(running, [guest.proceed(), session.Type("x")])?
  let second = guest.serve(kit, allowance: grant)?
  let loaded = session.play(second, [guest.restore()])?
  let again = field(second, "Seccomp")?
  Ok([@lines, filter, first, @loaded, again, guest.perform(second, [guest.proceed(), session.Type("x")])?].join("\n"))
}

proc denied(kit: guest.Kit) -> Result[Str] {
  let actions = ["nothing", "file", "program", "internet socket", "packet socket", "mount", "root directory", "signal to another process"]
  let lines = collect {
    for action in actions {
      let ended = unit.attempt(kit, "confined", words: [action])?
      let outcome = if ended.status == SIGSYS { "killed" } else if ended.status == 0 { ended.shown.trim() } else { "failed" }
      yield if action == "program" { f"program: {if (kit.dir / "program-ran").exists()? { "ran" } else { "did not run" }}" } else { f"{action}: {outcome}" }
    }
  }
  Ok(lines.join("\n"))
}

# The jail.

# A directory for the monitor to stay in and one beside it that it must not reach.
type Prison = {kit: guest.Kit, inside: Path, outside: Path}

proc prepared(kit: guest.Kit, operations: List[probe.Op]) -> Result[Prison] {
  let inside = kit.dir / "inside"
  let outside = kit.dir / "outside"
  for dir in [inside, outside] {
    dir.mkdir()
    guest.prepare({...kit, dir}, operations)
    (dir / "disk").write(guest.nonce(length: 32768)?)
  }
  Ok(Prison(kit:, inside:, outside:))
}

pure jailed(kit: guest.Kit, words: List[Str]) -> session.Subject { {...kit.subject, program: ["/runtime", JAIL, "--", @words, "--"]} }

const PLAIN = ["--id", "one", "--dir", "/work/inside"]

# Runs a machine from a configuration file in the jail.
proc confined(prison: Prison, text: Str, words: List[Str] = PLAIN) -> Result[session.Session] {
  (prison.inside / "machine.json").write(text)
  session.open(jailed(prison.kit, words), prison.kit.dir, guest.logged(["--no-api", "--config-file", "machine.json"]))
}

# Starts a monitor in the jail whose API socket is where the harness expects it.
proc served(prison: Prison, words: List[Str] = PLAIN) -> Result[session.Session] {
  let running = session.open(jailed(prison.kit, words), prison.kit.dir, guest.logged(["--api-sock", "api.sock"]))?
  Ok({...running, api: prison.inside / "api.sock"})
}

proc unusable(prison: Prison, drives: List[Str], kernels: List[Str]) -> Result[List[Str]] {
  let texts = [{name: f"disk {file}", text: guest.configuration(guest.Machine(disks: [guest.Disk(file:)]))?} for file in drives]
  let more = [{name: f"kernel {kernel}", text: guest.configuration(guest.Machine(kernel:))?} for kernel in kernels]
  Ok(collect { for {name, text} in [@texts, @more] { yield f"{name}: {guest.refusal(confined(prison, text)?)?}" } })
}

proc jail(kit: guest.Kit) -> Result[Str] {
  let prison = prepared(kit, waiting())?
  (kit.dir / "link").symlink(to: prison.inside)
  let running = confined(prison, guest.configuration(guest.Machine())?)?
  let shown = [f"started {session.printed(running, "waiting")?}", @fields(running, ["NoNewPrivs", "CapEff"])?]
  let ended = guest.perform(running, [session.Type("x")])?
  let long = "a".repeat(65)?
  let wrong = collect {
    for words in [
      ["--id", "", "--dir", "/work/inside"], ["--id", long, "--dir", "/work/inside"], ["--id", "a/b", "--dir", "/work/inside"], ["--id", "a.b", "--dir", "/work/inside"],
      ["--dir", "/work/inside"], ["--id", "one"], ["--id", "one", "--dir", "inside"], ["--id", "one", "--dir", "/work/absent"], ["--id", "one", "--dir", "/work/link"],
      ["--id", "one", "--dir", "/work/inside/kernel"], [@PLAIN, "--unknown", "1"], [@PLAIN, "--resource-limit", "cpu=1"], [@PLAIN, "--resource-limit", "fsize"],
      [@PLAIN, "--resource-limit", "fsize=-1"],
    ] {
      let refused = confined(prison, guest.configuration(guest.Machine())?, words:)?
      let status = session.finished(refused, 10000)?
      session.close(refused)
      yield f"{words.join(" ").replace(long, with: "<65>")}: {status ?? -1}"
    }
  }
  Ok([@shown, ended, @wrong].join("\n"))
}

# Names that are no regular file, and files outside the jail.
proc paths(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("ran")])
  fs.mkfifo(kit.dir / "pipe", 0o600)
  let open = collect {
    for name in ["pipe", ".", "/dev/zero", "absent/disk", ""] {
      yield f"disk {name}: {guest.refusal(guest.start(kit, guest.Machine(disks: [guest.Disk(file: name)]))?)?}"
      yield f"kernel {name}: {guest.refusal(guest.start(kit, guest.Machine(kernel: name))?)?}"
    }
  }
  let prison = prepared(kit, waiting())?
  let control = confined(prison, guest.configuration(guest.Machine(disks: [guest.Disk()]))?)?
  let begun = session.printed(control, "waiting")?
  session.close(control)
  let outside = unusable(prison, ["/work/outside/disk", "../outside/disk", "/work/inside/../outside/disk"], ["/work/outside/kernel", "../outside/kernel"])?
  let running = served(prison)?
  let lines = session.play(running, [
    @guest.configure(guest.Machine())?, session.start(), session.Await("waiting"), guest.suspend(), guest.snapshot(state: "../outside/state", memory: "../outside/memory"), guest.snapshot(),
  ])?
  session.close(running)
  let left = [f"left {name}" for name in ["state", "memory"] if (prison.outside / name).exists()?]
  Ok([@open, f"in the jail {begun}", @outside, @lines, @left].join("\n"))
}

proc links(kit: guest.Kit) -> Result[Str] {
  let prison = prepared(kit, waiting())?
  let inside = prison.inside
  (inside / "near").symlink(to: p"disk")
  (inside / "far").symlink(to: p"../outside/disk")
  (inside / "far-kernel").symlink(to: p"../outside/kernel")
  (inside / "loop").symlink(to: p"loop")
  (inside / "directory").symlink(to: p"../outside")
  (inside / "state").symlink(to: p"../outside/state")
  (inside / "memory").symlink(to: p"../outside/memory")
  for name in ["state", "memory"] { (prison.outside / name).write("kept") }
  let control = confined(prison, guest.configuration(guest.Machine(disks: [guest.Disk(file: "near")]))?)?
  let begun = session.printed(control, "waiting")?
  session.close(control)
  let refused = unusable(prison, ["far", "loop", "directory/disk"], ["far-kernel", "directory/kernel"])?
  let running = served(prison)?
  # Whether the snapshot fails or replaces the links, nothing outside may change.
  let _ = session.play(running, [@guest.configure(guest.Machine())?, session.start(), session.Await("waiting"), guest.suspend(), guest.snapshot()])?
  let after = session.play(running, [session.get("/")])?
  session.close(running)
  let kept = [f"{name} outside {(prison.outside / name).read_text()?}" for name in ["state", "memory"]]
  Ok([f"near {begun}", @refused, @after, @kept].join("\n"))
}

# The files, devices and pipes the monitor holds, without sockets and kernel objects.
proc held(running: session.Session) -> Result[Str] {
  Ok(distinct([path.split("/")[-1] for path in session.descriptors(running)? if path.starts_with("/")]))
}

proc descriptors(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  let _ = filled(kit)?
  let _ = filled(kit, name: "second")?
  let machine = guest.Machine(disks: [guest.Disk(), guest.Disk(id: "second", file: "second", read_only: true)], vsock: true)
  let running = guest.serve(kit)?
  let lines = session.play(running, [@guest.configure(machine)?, session.start(), session.Await("waiting")])?
  let before = held(running)?
  let more = session.play(running, [guest.suspend(), guest.snapshot(), guest.proceed()])?
  let after = held(running)?
  Ok([@lines, before, @more, after, guest.perform(running, [session.Type("x")])?].join("\n"))
}

proc closed(path: Path) -> Result[Str] { Ok(if path.metadata()?.mode % 64 == 0 { "for its owner only" } else { "open to others" }) }

proc sockets(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  let running = guest.serve(kit)?
  let lines = session.play(running, [@guest.configure(guest.Machine(vsock: true))?, session.start(), session.Await("waiting")])?
  let modes = [f"{name} {closed(kit.dir / name)?}" for name in ["api.sock", "v.sock"]]
  let ended = guest.perform(running, [session.Type("x")])?
  let taken = collect {
    for kind in ["file", "socket"] {
      for name in ["api.sock", "v.sock"] { (kit.dir / name).remove(missing_ok: true) }
      if kind == "file" { (kit.dir / "api.sock").write("kept") } else { unix.close_fd(unix.listen_stream(kit.dir / "api.sock")?) }
      yield f"over a {kind}: {guest.refusal(session.open(kit.subject, kit.dir, guest.logged(["--api-sock", "api.sock"]))?)?}"
      yield f"afterwards a {(kit.dir / "api.sock").metadata()?.kind}"
    }
  }
  Ok([@lines, @modes, ended, @taken].join("\n"))
}

proc secrets(kit: guest.Kit) -> Result[Str] {
  let secret = guest.nonce()?.hex()
  (kit.dir / "disk").write(bytes.concat([bytes.from_text(secret), bytes.zero(4064)?]))
  guest.prepare(kit, [
    probe.copy(at(1), bytes.from_text(secret)), @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), bytes.from_text(secret)),
    @disk.perform(0, 2, disk.Request(kind: disk.WRITE, sector: 1, address: at(1)))?, @waiting(),
  ])
  (kit.dir / "log").write("")
  let running = guest.serve(kit, words: ["--level", "Trace", "--log-path", "log"])?
  let lines = session.play(running, [
    @guest.configure(disk.machine())?, session.start(), session.Await("waiting"), guest.suspend(), guest.snapshot(), guest.proceed(), session.Type("x"), session.Finish(20000),
  ])?
  let said = f"{(kit.dir / "log").read_text()?}{session.console(running)?}{session.errors(running)?}"
  session.close(running)
  let modes = [f"{name} {closed(kit.dir / name)?}" for name in ["state", "memory"]]
  Ok([@lines, f"told {secret in said}", @modes].join("\n"))
}

proc network_grant(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  let grant = {kvm: true, network: true}
  let shown = collect {
    for {name, machine} in [{name: "without", machine: guest.Machine()}, {name: "with", machine: guest.Machine(tap: "tap0")}] {
      let running = started(kit, machine, allowance: grant)?
      let count = [path for path in session.descriptors(running)? if path.ends_with("/tun")].len()
      yield f"{name} a network: {count} interfaces"
      yield guest.perform(running, [session.Type("x"), session.Capture([])])?
    }
    yield f"no such interface: {guest.refusal(guest.start(kit, guest.Machine(tap: "tap9"), allowance: grant)?)?}"
    yield f"not granted: {guest.refusal(guest.start(kit, guest.Machine(tap: "tap0"))?)?}"
  }
  Ok(shown.join("\n"))
}

const IDLE = 100
const FILES = 64
const LARGEST = 268435456

proc quotas(kit: guest.Kit) -> Result[Str] {
  let prison = prepared(kit, [@waiting(), probe.say("moved"), probe.serial_read(ms: 60000)])?
  let running = served(prison, words: [@PLAIN, "--resource-limit", f"fsize={LARGEST}", "--resource-limit", f"no-file={FILES}"])?
  let lines = session.play(running, [
    @guest.configure(guest.Machine())?, session.start(), session.Await("waiting"),
  ])?
  let limits = [
    [part for part in line.split("  ") if part != ""] |> map { |part| part.trim() } |> collect
    for line in fp"/proc/{session.monitor(running)?}/limits".read_text()?.lines() if line.starts_with("Max file size") or line.starts_with("Max open files")
  ]
  let idle = collect { for _ in range(IDLE) { if let Ok(fd) = unix.connect_stream(prison.inside / "api.sock", 1s) { yield fd } } }
  let more = session.play(running, [session.Type("x"), session.Await("moved")])?
  let bounded = session.descriptors(running)?.len() <= FILES
  for fd in idle { unix.close_fd(fd) }
  let ended = guest.perform(running, [session.get("/"), session.Type("x")])?
  Ok([@lines, @[limit.join(" ") for limit in limits], @more, f"bounded {bounded}", ended].join("\n"))
}

# Every process whose arguments name the case directory.
proc related(kit: guest.Kit) -> Result[Int] {
  Ok([entry.pid for entry in process.list()? if kit.dir.display() in entry.argv].len())
}

proc reap(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, waiting())
  let shown = collect {
    for ending in ["guest", "TERM", "INT", "KILL"] {
      let running = started(kit, guest.Machine(vcpus: 2, vsock: true))?
      let monitor = session.monitor(running)?
      let children = [entry.pid for entry in process.list()? if entry.parent_pid == monitor].len()
      yield f"{ending}: {children} children"
      if ending == "guest" { unix.write_all_fd(running.input, b"x") } else { process.kill(monitor, ending) }
      yield f"ended {session.finished(running, 3000)? != null}, left {related(kit)?}"
      session.close(running)
      (kit.dir / "v.sock").remove(missing_ok: true)
    }
  }
  Ok(shown.join("\n"))
}

# What a guest writes where it should not. The addresses in the rings are chosen
# so that no device writes over the probe itself.
proc malformed(kit: guest.Kit) -> Result[Str] {
  let _ = filled(kit)?
  let numbers = guest.nonce(length: 4096)?
  let any = collect { for index in range(512) { yield bytes.read_le(numbers, 4, index * 8) ?? 0 } }
  let strange = collect {
    for index in range(0, 120) {
      let register = any[index] % 1024 * 4 + (if any[index] % 7 == 0 { 1 } else { 0 })
      yield probe.write(virtio.window(index % 3) + register, any[index + 120], width: [1, 2, 4, 8][any[index + 240] % 4])
      yield probe.read(virtio.window(index % 3) + register)
    }
  }
  let rings = collect {
    for device in range(3) {
      yield @virtio.start(device)
      for round in range(8) {
        let place = device * 24 + round * 3
        yield virtio.descriptor(0, 0, 1125899906842624 + any[place], any[place + 1], flags: any[place + 2] % 65536, next: any[place + 1] % 65536)?
        yield @virtio.offer(0, round + 1, any[place] % 32)
        yield virtio.notify(device, any[place + 2] % 4)
      }
      yield probe.pause(5)
    }
  }
  let ports = collect { for index in range(40) { yield probe.port_in(4096 + any[index] % 57344, width: [1, 2, 4][index % 3]) } }
  guest.prepare(kit, [@strange, @rings, @ports, probe.write(4276092928 + 4080, 0), probe.say("survived"), probe.serial_read(ms: 60000)])
  let running = guest.serve(kit, allowance: {kvm: true, network: true})?
  let lines = session.play(running, [
    @guest.configure(guest.Machine(disks: [guest.Disk()], tap: "tap0", vsock: true))?, session.start(), session.Await("survived"), session.get("/"), session.Type("x"), session.Finish(20000),
  ])
  session.close(running)
  Ok((lines?).join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "nonroot" => nonroot(kit)
    "no-new-privs" => no_new_privileges(kit)
    "thread-filter" => thread_filter(kit)
    "allowed" => allowed(kit)
    "denied" => denied(kit)
    "jail" => jail(kit)
    "path" => paths(kit)
    "symlink" => links(kit)
    "fd" => descriptors(kit)
    "socket" => sockets(kit)
    "secret" => secrets(kit)
    "network-grant" => network_grant(kit)
    "quotas" => quotas(kit)
    "reap" => reap(kit)
    "malformed" => malformed(kit)
    else => fail f"no case SEC/{name}"
  }
}
