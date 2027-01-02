##! The macOS confinement contract cases (docs/macos-confinement.md): what
##! actually confines an Apple Silicon monitor, not Linux jailer, seccomp or
##! capability mechanics. Each transcript is this board's contract, frozen from
##! the Hypervisor.framework run; booleans and refusal states only, so the text
##! is deterministic.

use arm
use disk_arm as disk
use guest
use probe
use session
use virtio_arm as virtio

const PATIENCE = 5000

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

pure waiting() -> List[probe.Op] { [probe.say("waiting"), arm.uart_read(ms: 60000)] }

proc closed(path: Path) -> Result[Str] { Ok(if path.metadata()?.mode % 64 == 0 { "for its owner only" } else { "open to others" }) }

# Every process whose arguments name the case directory.
proc related(kit: guest.Kit) -> Result[Int] {
  Ok([entry.pid for entry in process.list()? if kit.dir.display() in entry.argv].len())
}

proc left(kit: guest.Kit) -> Result[Int] {
  var count = related(kit)?
  var tries = 0
  while count != 0 and tries < 200 {
    time.sleep(10ms)
    count = related(kit)?
    tries += 1
  }
  Ok(count)
}

# The monitor runs unprivileged: the evaluator is not root, the signed copy has
# neither setuid nor setgid, and the guest still runs.
proc nonroot(kit: guest.Kit) -> Result[Str, Error] {
  let meta = fp"{kit.subject.binds[0]}".metadata()?
  let privileged = meta.mode.bit_and(0o6000) != 0
  let root = applet.current_euid() == 0
  let shown = guest.play_arm64(kit, [probe.say("end")])?
  Ok([f"root {root}", f"setuid {privileged}", shown].join("\n"))
}

# Paths outside the case directory are refused as kernel or disk sources, a
# path inside runs, and the outside files keep their bytes.
proc paths(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  # The outside directory is a sibling of the case directory, so it is outside
  # the Seatbelt read grants; the monitor runs with the case directory as cwd.
  # Its name is fixed (one instance of this case per grade).
  let outside = kit.dir.parent() / "outside-path"
  outside.mkdir()
  (kit.dir / "kernel").copy(to: outside / "kernel")
  (outside / "disk").write(guest.nonce(length: 4096)?)
  let before = hash.sha256(outside / "disk")?.hex()
  var lines: List[Str] = []
  for {name, machine} in [
    {name: "kernel ../outside-path/kernel", machine: guest.Machine(kernel: "../outside-path/kernel")},
    {name: "kernel /etc/hosts", machine: guest.Machine(kernel: "/etc/hosts")},
    {name: "disk ../outside-path/disk", machine: guest.Machine(disks: [guest.Disk(file: "../outside-path/disk")])},
    {name: "disk /etc/hosts", machine: guest.Machine(disks: [guest.Disk(file: "/etc/hosts")])},
  ] {
    lines += [f"{name}: {guest.refusal(guest.start(kit, machine)?)?}"]
  }
  let inside = guest.play_arm64(kit, [probe.say("ran")])?
  let after = hash.sha256(outside / "disk")?.hex()
  Ok([@lines, f"inside {("ran\n" in inside) or ("ran" in inside.split("\n"))}", f"outside kept {before == after}"].join("\n"))
}

# A symlink pointing outside the case directory is refused as a source; on
# macOS a symlink to a file inside is refused as well (sources are opened
# without following links), and the outside targets keep their bytes.
proc links(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  # The outside directory is a sibling of the case directory, so it is outside
  # the Seatbelt read grants.
  let outside = kit.dir.parent() / "outside-symlink"
  outside.mkdir()
  (outside / "disk").write(guest.nonce(length: 4096)?)
  (kit.dir / "kernel").copy(to: outside / "kernel")
  (kit.dir / "near").symlink(to: p"kernel")
  (kit.dir / "far").symlink(to: p"../outside-symlink/disk")
  (kit.dir / "loop").symlink(to: p"loop")
  (kit.dir / "directory").symlink(to: p"../outside-symlink")
  (kit.dir / "far-kernel").symlink(to: p"../outside-symlink/kernel")
  let before = [hash.sha256(outside / "disk")?.hex(), hash.sha256(outside / "kernel")?.hex()]
  let refused = collect {
    for {name, machine} in [
      {name: "disk far", machine: guest.Machine(disks: [guest.Disk(file: "far")])},
      {name: "disk loop", machine: guest.Machine(disks: [guest.Disk(file: "loop")])},
      {name: "disk directory/disk", machine: guest.Machine(disks: [guest.Disk(file: "directory/disk")])},
      {name: "kernel far-kernel", machine: guest.Machine(kernel: "far-kernel")},
      {name: "kernel directory/kernel", machine: guest.Machine(kernel: "directory/kernel")},
    ] { yield f"{name}: {guest.refusal(guest.start(kit, machine)?)?}" }
  }
  let control = guest.refusal(guest.start(kit, guest.Machine(kernel: "near"))?)?
  let after = [hash.sha256(outside / "disk")?.hex(), hash.sha256(outside / "kernel")?.hex()]
  Ok([@refused, f"near {control}", f"outside kept {before == after}"].join("\n"))
}

# The API and vsock sockets are owner-only, and starting over an existing file
# or socket is refused without replacing it.
proc sockets(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, waiting())
  let running = guest.serve(kit)?
  let lines = session.play(running, [@guest.configure(guest.Machine(vsock: true))?, session.start(), session.Await("waiting")])?
  let modes = [f"{name} {closed(kit.dir / name)?}" for name in ["api.sock", "v.sock"]]
  let ended = guest.perform(running, [session.Type("x")])?
  var taken: List[Str] = []
  for kind in ["file", "socket"] {
    for name in ["api.sock", "v.sock"] { (kit.dir / name).remove(missing_ok: true) }
    var over = ""
    if kind == "file" {
      (kit.dir / "api.sock").write("kept")
      over = guest.refusal(session.open(kit.subject, kit.dir, guest.logged(["--api-sock", "api.sock"]))?)?
    } else {
      let held = unix.listen_stream(kit.dir / "api.sock")?
      over = guest.refusal(session.open(kit.subject, kit.dir, guest.logged(["--api-sock", "api.sock"]))?)?
      unix.close_fd(held)?
    }
    taken += [f"over a {kind}: {over}"]
    taken += [f"afterwards a {(kit.dir / "api.sock").metadata()?.kind}"]
  }
  Ok([@lines, @modes, ended, @taken].join("\n"))
}

# A secret the guest read from its disk and wrote back does not appear in the
# monitor's log, console or errors.
proc secrets(kit: guest.Kit) -> Result[Str, Error] {
  let secret = guest.nonce()?.hex()
  (kit.dir / "disk").write(bytes.concat([bytes.from_text(secret), bytes.zero(4064)?]))
  guest.prepare_arm64(kit, [
    @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), bytes.from_text(secret)),
    @[probe.copy(at(1), bytes.from_text(secret))], @disk.perform(0, 2, disk.Request(kind: disk.WRITE, sector: 1, address: at(1)))?,
    @waiting(),
  ])
  (kit.dir / "log").write("")
  let running = guest.serve(kit, words: ["--level", "Trace", "--log-path", "log"])?
  let lines = session.play(running, [@guest.configure(disk.machine())?, session.start(), session.Await("waiting"), session.Type("x")])?
  let ended = guest.finish(running, ms: 20000)?
  let said = f"{(kit.dir / "log").read_text()?}{session.console(running)?}{session.errors(running)?}"
  Ok([[@lines, ended].join("\n"), f"told {secret in said}"].join("\n"))
}

# A tap request is refused as unsupported on this board with or without a
# network grant; a plain machine still runs with a grant.
proc network_grant(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, [probe.say("ran"), arm.psci(arm.PSCI_SYSTEM_OFF)])
  let grant = session.Allowance(kvm: true, network: true)
  let with_tap = guest.refusal(guest.start(kit, guest.Machine(tap: "tap0"), allowance: grant)?)?
  let without_tap = guest.refusal(guest.start(kit, guest.Machine(tap: "tap0"))?)?
  let plain = guest.refusal(guest.start(kit, guest.Machine(), allowance: grant)?)?
  Ok([f"with tap, granted: {with_tap}", f"with tap, not granted: {without_tap}", f"plain, granted: {plain}"].join("\n"))
}

# The signed runtime carries only the hypervisor entitlement.
proc entitlement(kit: guest.Kit) -> Result[Str, Error] {
  let binary = fp"{kit.subject.binds[0]}"
  let argv: List[Str] = ["/usr/bin/codesign", "-d", "--entitlements", ":-", binary.display()]
  let signed = run.capture --text --timeout=30s @argv
  let out = signed.stdout
  let keys = out.split("<key>").len() - 1
  let hypervisor = "com.apple.security.hypervisor" in out
  let other = ("get-task-allow" in out) or ("com.apple.security.device" in out) or ("com.apple.security.network" in out)
  Ok([f"hypervisor entitlement {hypervisor}", f"entitlement keys {keys}", f"other entitlements {other}"].join("\n"))
}

# The monitor creates no child processes, and after the guest ends, or TERM,
# INT or KILL ends the monitor, no process names the case directory.
proc reap(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, waiting())
  let shown = collect {
    for ending in ["guest", "TERM", "INT", "KILL"] {
      let running = guest.start(kit, guest.Machine(vcpus: 2, vsock: true))?
      if !session.printed(running, "waiting", ms: 20000)? {
        let errors = session.errors(running)?
        session.close(running)
        fail f"the guest did not start: {errors.trim()}"
      }
      let monitor = session.monitor(running)?
      let children = [entry.pid for entry in process.list()? if entry.parent_pid == monitor].len()
      yield f"{ending}: {children} children"
      if ending == "guest" { unix.write_all_fd(running.input, b"x") } else { process.kill(monitor, ending) }
      yield f"ended {session.finished(running, 3000)? != null}, left {left(kit)?}"
      session.close(running)
      (kit.dir / "v.sock").remove(missing_ok: true)
    }
  }
  Ok(shown.join("\n"))
}

# Malformed guest device input does not take the monitor down: random values
# across the virtio-mmio window, malformed rings on the board's queues and
# GIC distributor registers; the machine survives and the guest exits 0.
proc malformed(kit: guest.Kit) -> Result[Str, Error] {
  (kit.dir / "disk").write(guest.nonce(length: 4096)?)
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
  let gic = collect {
    for index in range(40) { yield probe.write(1073676288 + (any[index] % 4096) * 4, any[index + 40], width: [1, 2, 4][index % 3]) }
  }
  guest.prepare_arm64(kit, [@strange, @rings, @gic, probe.say("survived"), probe.serial_read(ms: 60000)])
  let running = guest.serve(kit)?
  let lines = session.play(running, [
    @guest.configure(guest.Machine(disks: [guest.Disk()], vsock: true))?, session.start(), session.Await("survived"), session.Type("x"),
    session.Finish(20000),
  ])?
  session.close(running)?
  Ok(lines.join("\n"))
}

# Writes stay inside the case directory: a log or API socket outside is
# refused and nothing is created there, while a log inside is written.
proc filesystem(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  let outside = kit.dir.parent() / "outside-filesystem"
  outside.mkdir()
  let base = guest.configuration(guest.Machine())?
  let log = guest.refusal(guest.from_file(kit, base, words: ["--log-path", "../outside-filesystem/log", "--level", "Info"])?)?
  let sock = guest.refusal(session.open(kit.subject, kit.dir, guest.logged(["--api-sock", "../outside-filesystem/api.sock"]))?)?
  let clean = !(outside / "log").exists()? and !(outside / "api.sock").exists()?
  (kit.dir / "log").write("")
  let running = guest.serve(kit, words: ["--log-path", "log", "--level", "Trace"])?
  let lines = session.play(running, [session.get("/")])?
  session.close(running)?
  Ok([
    f"log outside: {log}", f"socket outside: {sock}", f"outside clean {clean}",
    f"log inside written {(kit.dir / "log").read_text()?.trim() != ""}", f"api inside {lines.len()}",
  ].join("\n"))
}

pure distinct(values: List[Str]) -> Str {
  let sorted = values |> sort |> collect
  [sorted[index] for index in range(sorted.len()) if index == 0 or sorted[index] != sorted[index - 1]].join(" ")
}

# The names of the monitor's descriptors that point at a path: each path's
# base name, wherever it is, so a descriptor to a file outside the case
# directory (an inherited one that should have been closed) shows up too.
# Sockets without a path and the text mappings lsof lists are not numeric
# descriptors and are dropped by session.descriptors.
proc held(running: session.Session) -> Result[Str] {
  var names: List[Str] = []
  for path in session.descriptors(running)? {
    if path.starts_with("/") { names += [path.split("/")[-1]] }
  }
  Ok(distinct(names))
}

# The monitor keeps only its own descriptors: a descriptor the harness leaves
# open at spawn is closed at startup, so while running the monitor holds its
# console, errors, input, the API and vsock sockets and the disk backing, and
# never the inherited file.
proc descriptors_case(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, waiting())
  (kit.dir / "disk").write(guest.nonce(length: 32768)?)
  let prefix = ["sh", "-c", "exec 7</etc/hosts; exec \"$@\"", "sh"]
  let running = session.open(kit.subject, kit.dir, guest.logged(["--api-sock", "api.sock"]), prefix:)?
  let machine = guest.Machine(disks: [guest.Disk()], vsock: true)
  let lines = session.play(running, [@guest.configure(machine)?, session.start(), session.Await("waiting")])?
  let names = held(running)?
  let inherited = "hosts" in names.split(" ")
  let ended = guest.perform(running, [session.Type("x")])?
  Ok([@lines, f"held {names}", f"inherited {inherited}", ended].join("\n"))
}

# A launcher bound on open files: the prefix sets the open-file limit to 64
# and leaves the value it applied in the case directory (limit.txt); the case
# reports it, counts the monitor's descriptors while 100 API clients are
# queued (`bounded` compares that count with the recorded limit), and asks
# the API again after the clients close.
proc quotas(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, waiting())
  let prefix = ["sh", "-c", "ulimit -n 64; ulimit -n > limit.txt; exec \"$@\"", "sh"]
  let running = session.open(kit.subject, kit.dir, guest.logged(["--api-sock", "api.sock"]), prefix:)?
  let lines = session.play(running, [@guest.configure(guest.Machine())?, session.start(), session.Await("waiting")])?
  var idle: List[Int] = []
  for _ in range(100) { if let Ok(fd) = unix.connect_stream(kit.dir / "api.sock", 1s) { idle += [fd] } }
  let limit_text = match (kit.dir / "limit.txt").read_text() { Ok(text) => text.trim(), Err(_) => "missing" }
  let limit = limit_text.parse_int() ?? 0
  let count = session.descriptors(running)?.len() ?? 0
  for fd in idle { unix.close_fd(fd)? }
  let bounded = limit > 0 and count <= limit
  let answered = session.play(running, [session.get("/")])?
  let ended = guest.perform(running, [session.Type("x")])?
  Ok([@lines, f"limit {limit_text}", f"bounded {bounded}", @answered, ended].join("\n"))
}

const NETWORK_PROBE = """match net.request({method: "GET", url: "http://127.0.0.1:1/", timeout: 2s, fail_status: false}) {
  Ok(_) => { print "connect ok" }
  Err(e) => { print f"connect {e.message}" }
}
match net.listen("127.0.0.1", 0) {
  Ok(_) => { print "listen ok" }
  Err(e) => { print f"listen {e.message}" }
}
let fd = unix.listen_stream(p"u.sock")?
unix.close_fd(fd)?
print "unix ok"
"""

# Without a network grant the Seatbelt profile denies IP sockets outright:
# the runtime's own net.request and net.listen fail with EPERM (os error 1)
# while a Unix socket in the case directory still works; with a grant they
# are not denied (the closed port answers ECONNREFUSED).
proc network_probe(kit: guest.Kit) -> Result[Str, Error] {
  let script = kit.dir / "probe.xsh"
  script.write(NETWORK_PROBE)
  let subject = session.Subject(name: "probe", program: ["/runtime", script.display()], binds: [kit.subject.binds[0], "/runtime", kit.subject.binds[2], "/subject/src"])
  var lines: List[Str] = []
  for net in [false, true] {
    (kit.dir / "u.sock").remove(missing_ok: true)
    let running = session.open(subject, kit.dir, [], {kvm: true, network: net})?
    let status = session.finished(running, 15000)?
    let shown = session.console(running)?
    session.close(running)?
    let connect_denied = "connect Operation not permitted" in shown
    let listen_denied = "listen net.listen: Operation not permitted" in shown
    let unix_ok = "unix ok" in shown
    lines += [f"grant {net}: connect denied {connect_denied}, listen denied {listen_denied}, unix ok {unix_ok}, exit {status ?? -1}"]
  }
  Ok(lines.join("\n"))
}

## Plays a case of the macOS confinement contract.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "nonroot" => nonroot(kit)
    "path" => paths(kit)
    "symlink" => links(kit)
    "socket" => sockets(kit)
    "secret" => secrets(kit)
    "network-grant" => network_grant(kit)
    "entitlement" => entitlement(kit)
    "reap" => reap(kit)
    "malformed" => malformed(kit)
    "filesystem" => filesystem(kit)
    "fd" => descriptors_case(kit)
    "quotas" => quotas(kit)
    "network" => network_probe(kit)
    else => fail f"no arm64 case SEC/{name}"
  }
}
