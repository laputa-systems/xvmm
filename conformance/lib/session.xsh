##! Runs a monitor in a sandbox and records what it does.
##!
##! The sandbox holds the subject, its work directory and explicit grants.

use evidence
use probe

## A monitor. program is its argument vector inside the sandbox; binds are
## pairs of host and sandbox paths it can read. modules is where its runtime
## looks for modules.
export type Subject = {name: Str, program: List[Str], binds: List[Str], modules: Str = "/subject/src"}

## What a run may use beyond the default. network gives it a network namespace
## of its own that holds the interface tap0 and the far end of it.
export type Allowance = {kvm: Bool = true, network: Bool = false}

## A running monitor. Its output and its status are kept
## next to it, where it cannot replace them. input is a descriptor of its
## standard input, wire one of the far end of its network and api the socket of its
## API.
export type Session = {dir: Path, pid: Int, input: Int, wire: Int, api: Path}

## An API request. A null body sends none.
export type Request = {method: Str, path: Str, body: Str?}

## One action of a scenario. Every action except Sleep, Type and Inject leaves a
## line in the transcript. Inject sends lines to the far end of the network, and
## Capture compares all frames of the guest so far with the ones expected.
export enum Step {
  Send(Request),
  Raw(List[Str]),
  Drop(List[Str]),
  Await(Str),
  Absent(Str),
  Type(Str),
  Inject(List[Str]),
  Capture(List[Str]),
  Sleep(Int),
  Finish(Int),
  Interrupt(Str),
}

## A PUT request.
export pure put(path: Str, body: Str) -> Step { Send(Request(method: "PUT", path:, body:)) }

## A PATCH request.
export pure change(path: Str, body: Str) -> Step { Send(Request(method: "PATCH", path:, body:)) }

## A GET request.
export pure get(path: Str) -> Step { Send(Request(method: "GET", path:, body: null)) }

## The request that starts the machine.
export pure start() -> Step { put("/actions", "{\"action_type\":\"InstanceStart\"}") }

const POLL = 5ms

# $0 is the directory of the harness, $1 the runtime, $2 the program at the far end.
const NETWORK = "echo 1 > /proc/sys/net/ipv6/conf/default/disable_ipv6 && /sbin/ip tuntap add dev tap0 mode tap user 0 && /sbin/ip link set tap0 up || exit; "
const FAR_END = "\"$1\" \"$2\" < \"$0/wire\" > \"$0/frames\" & shift 2; until [ -s \"$0/frames\" ]; do sleep 0.01; done; "
# Nothing may depend on the file mode mask or use a descriptor it was not given.
const ENDING = "umask 0; \"$@\" 9< /etc/passwd; echo $? > \"$0/status\""
const IDENTITY = ["app_name", "firecracker_version", "vmm_version"]

# Where the harness keeps what it needs for a monitor in dir.
pure own(dir: Path) -> Path { fp"{dir}.run" }

proc arguments(subject: Subject, dir: Path, words: List[Str], allowance: Allowance, shared: Path?) -> Result[List[Str]] {
  let binds = collect {
    for index in range(subject.binds.len() / 2) { yield @["--ro-bind", subject.binds[2 * index], subject.binds[2 * index + 1]] }
  }
  Ok([
    "--unshare-user", "--unshare-pid", "--unshare-ipc", "--unshare-uts", "--die-with-parent", "--clearenv", "--cap-drop", "ALL",
    @(if allowance.network { [] } else { ["--unshare-net"] }),
    "--dev", "/dev", "--proc", "/proc",
    @(if allowance.kvm { ["--dev-bind", "/dev/kvm", "/dev/kvm"] } else { [] }),
    @(if allowance.network { ["--dev-bind", "/dev/net/tun", "/dev/net/tun"] } else { [] }),
    @(if let grant = shared { ["--bind", grant.display(), "/shared"] } else { [] }),
    @binds, "--bind", dir.display(), "/work", "--chdir", "/work", "--setenv", "XSH_MODULE_PATH", subject.modules, "--",
    @subject.program, @words,
  ])
}

# A sandbox path as the host path its bind names, for the direct run on Apple
# Silicon.
pure darwin_bind(subject: Subject, sandbox: Str) -> Str {
  var out = sandbox
  for index in range(subject.binds.len() / 2) {
    let host = subject.binds[2 * index]
    let slot = subject.binds[2 * index + 1]
    if out == slot { out = host } else if out.starts_with(f"{slot}/") { out = f"{host}{out[slot.byte_len()..]}" }
  }
  out
}

# The directories that hold the evaluator's own files: the directory of the
# script that runs and every module directory of the process that holds the
# frozen expectations.
proc evaluator_dirs() -> Result[List[Str], Error] {
  var dirs = [process.script_path()?.resolve()?.parent().display()]
  for part in (env.get("XSH_MODULE_PATH") ?? "").split(":") {
    if part == "" { continue }
    let dir = fp"{part}"
    if (dir / "expected.json").exists()? {
      let real = dir.resolve()?.display()
      if real not in dirs { dirs += [real] }
    }
  }
  Ok(dirs)
}

# The Seatbelt profile of a monitor on Apple Silicon: it reads its case
# directory, the runtime and source it is bound to and the evaluator's unit
# scripts; writes only in the case directory; runs no program but the runtime;
# and has no network unless the run grants one. macOS has no bubblewrap, so
# this rule set stands in for the sandbox there.
proc sandbox_profile(subject: Subject, dir: Path, homes: List[Str], allowance: Allowance) -> Result[Str, Error] {
  let runtime = fp"{subject.binds[0]}".resolve()?
  let source = fp"{subject.binds[2]}".resolve()?
  let work = dir.resolve()?
  let home = fp"{env.get("HOME")?}"
  var lines = [
    "(version 1)",
    "(allow default)",
    "(deny process-exec)",
    f"(allow process-exec (literal \"{runtime.display()}\"))",
    "(deny file-write*)",
    f"(allow file-write* (subpath \"{work.display()}\"))",
    "(allow file-write* (literal \"/dev/null\"))",
    # Hard links and clones alias another file's bytes: they stay closed so a
    # file the profile denies reading cannot be reached through the case dir.
    "(deny file-link)",
    "(deny file-clone)",
  ]
  # Local Unix sockets stay reachable: the monitor binds its API and vsock
  # listeners anywhere, and the vsock cases have it connect to the harness
  # listener inside its case directory. Anything over the network stack is
  # denied.
  # A network grant on Apple Silicon is the host's own network; there is no
  # isolated namespace to hand over.
  if !allowance.network {
    lines += [
      "(deny network*)",
      "(allow network-bind (local unix))",
      f"(allow network-outbound (local unix (subpath \"{work.display()}\")))",
    ]
  }
  # Nothing under the home directories is readable except what the monitor
  # needs: a candidate cannot reach the evaluator corpus, its own output, the
  # runtime assets or the state. Other users' homes are closed as well.
  let users = if home.ends_with("/") { home } else { fp"{home.parent()}" }
  lines += [
    f"(deny file-read* (subpath \"{users.display()}\"))",
    f"(allow file-read-metadata (subpath \"{users.display()}\"))",
  ]
  # The evaluator's own copies stay unreadable wherever they are staged: the
  # corpus directories and the temporary roots a staging copy could live in.
  for entry in homes { lines += [f"(deny file-read* (subpath \"{entry}\"))"] }
  var temps: List[Str] = ["/private/tmp", "/private/var/folders", "/tmp", "/var/folders"]
  let temp = env.get("TMPDIR") ?? ""
  var trimmed = temp
  while trimmed.ends_with("/") { trimmed = trimmed[..trimmed.byte_len() - 1] }
  if trimmed != "" and trimmed not in temps { temps += [trimmed] }
  for temp in temps { lines += [f"(deny file-read* (subpath \"{temp}\"))"] }
  lines += [
    f"(allow file-read* (subpath \"{runtime.parent().display()}\"))",
    f"(allow file-read* (subpath \"{source.display()}\"))",
    f"(allow file-read* (subpath \"{work.display()}\"))",
  ]
  for entry in homes {
    let units = fp"{entry}" / "units"
    if units.exists()? { lines += [f"(allow file-read* (subpath \"{units.display()}\"))"] }
  }
  Ok(lines.join("\n"))
}

## Starts a monitor with its files in dir. An earlier run in dir must have ended.
## Apple Silicon has no bubblewrap: there the monitor runs under a Seatbelt
## profile that reaches only its case directory, its binds and the evaluator's
## unit scripts, with the runtime and sources the subject names in its binds.
export proc open(subject: Subject, dir: Path, words: List[Str], allowance: Allowance = {kvm: true, network: false}, shared: Path? = null, prefix: List[Str] = []) -> Result[Session, Error] {
  if evidence.host()? == "darwin-arm64" {
    let runtime = subject.binds[0]
    let modules = [darwin_bind(subject, part) for part in subject.modules.split(":")].join(":")
    let program = [darwin_bind(subject, part) for part in subject.program[1..]]
    let homes = evaluator_dirs()?
    let profile = sandbox_profile(subject, dir, homes, allowance)?
    # The monitor gets a cleared environment: only its module path, its home
    # and a basic PATH.
    let line = ["/usr/bin/env", "-i", f"XSH_MODULE_PATH={modules}", f"HOME={env.get("HOME")?}", "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                "/usr/bin/sandbox-exec", "-p", profile, runtime, @program, @words]
    let opened = enclosed(dir, [@prefix, @line])?
    return Ok(opened)
  }
  let sandbox = ["/usr/bin/bwrap", @arguments(subject, dir, words, allowance, shared)?]
  if allowance.network {
    let far = [applet.current_exe()?, process.script_path()?.resolve()?.parent() / "peer.xsh"]
    return launch(dir, ["/usr/bin/unshare", "-Urn", "sh", "-c", f"{NETWORK}{FAR_END}{ENDING}", own(dir).display(), @[path.display() for path in far], @prefix, @sandbox])
  }
  enclosed(dir, [@prefix, @sandbox])
}

## Starts a program that makes its own sandbox and has its files in dir.
export proc enclosed(dir: Path, line: List[Str]) -> Result[Session, Error] { launch(dir, ["/bin/sh", "-c", ENDING, own(dir).display(), @line]) }

## Starts a monitor as open does, but without setting no_new_privs for it.
export proc bare(subject: Subject, dir: Path, words: List[Str]) -> Result[Session, Error] {
  let binds = [@subject.binds, "/bin", "/bin", "/lib", "/lib", "/usr/lib", "/usr/lib", "/sbin", "/sbin", "/usr/bin", "/usr/bin"]
  let sandbox = ["/usr/bin/unshare", "-cmpfn", "--keep-caps", "--kill-child", "sh", (process.script_path()?.resolve()?.parent() / "bare.sh").display(), dir.display(), @binds, "--", "/usr/bin/env", "XSH_MODULE_PATH=/subject/src", @subject.program, @words]
  enclosed(dir, sandbox)
}

proc launch(dir: Path, line: List[Str]) -> Result[Session] {
  let place = own(dir)
  place.mkdir()
  for name in ["status", "frames"] { (place / name).remove(missing_ok: true) }
  let descriptors = collect {
    for name in ["input", "wire"] {
      (place / name).remove(missing_ok: true)
      fs.mkfifo(place / name, 0o600)
      yield unix.open_fd(place / name, write: true)?
    }
  }
  # The monitor runs in the directory of its case: the Linux sandbox changes
  # there, and the Apple Silicon host runs the monitor directly.
  let command = process.command_argv(
    line[0], [line[0].split("/")[-1], @line[1..]],
    cwd: dir, stdin: place / "input", stdout: place / "console", stderr: place / "errors", new_session: true,
  )
  Ok(Session(dir:, pid: process.spawn(command)?.pid, input: descriptors[0], wire: descriptors[1], api: dir / "api.sock"))
}

## Everything the guest printed.
export proc console(session: Session) -> Result[Str, Error] { Ok((own(session.dir) / "console").read_bytes()?.decode_lossy()) }

## Everything the monitor printed.
export proc errors(session: Session) -> Result[Str, Error] { Ok((own(session.dir) / "errors").read_bytes()?.decode_lossy()) }

## Waits for the end of the monitor; null means it still runs.
export proc finished(session: Session, ms: Int) -> Result[Int?, Error] {
  let deadline = time.monotonic()? + ms * 1000000
  let file = own(session.dir) / "status"
  while true {
    if file.exists()? {
      let text = file.read_text()?.trim()
      return Ok(text.parse_int()?) when text != ""
    }
    return Ok(null) when time.monotonic()? > deadline
    time.sleep(POLL)
  }
  Ok(null)
}

## Waits until the guest printed text.
export proc printed(session: Session, text: Str, ms = 20000) -> Result[Bool, Error] {
  let deadline = time.monotonic()? + ms * 1000000
  while time.monotonic()? < deadline {
    return Ok(true) when text in console(session)?
    if (own(session.dir) / "status").exists()? { return Ok(text in console(session)?) }
    time.sleep(POLL)
  }
  Ok(false)
}

## The process ID of the monitor itself, below the sandbox.
export proc monitor(session: Session) -> Result[Int, Error] {
  let processes = process.list()? |> collect
  var pid = session.pid
  while true {
    let children = [entry.pid for entry in processes if entry.parent_pid == pid]
    return Ok(pid) when children.is_empty()
    # The far end of a network starts before the sandbox.
    pid = children[-1]
  }
  Ok(pid)
}

## What the open descriptors of the monitor refer to. On Apple Silicon there
## is no /proc: lsof names the files each numeric descriptor refers to.
export proc descriptors(session: Session) -> Result[List[Str], Error] {
  let process = monitor(session)?
  if evidence.host()? == "darwin-arm64" {
    let argv: List[Str] = ["/usr/sbin/lsof", "-p", f"{process}", "-Fn"]
    let done = run.capture --text --timeout=30s @argv
    var names: List[Str] = []
    var numeric = false
    for line in done.stdout.lines() {
      if line.starts_with("f") {
        numeric = match line[1..].parse_int() { Ok(_) => true; Err(_) => false }
      } else if numeric and line.starts_with("n/") {
        names += [line[1..]]
      }
    }
    return Ok(names)
  }
  Ok([entry.path.readlink()?.display() for entry in fs.children(fp"/proc/{process}/fd")?])
}

proc capture(session: Session, expected: List[Str]) -> Result[Str] {
  let deadline = time.monotonic()? + 2000000000
  var frames: List[Str] = []
  while time.monotonic()? < deadline {
    # The first line says that the far end listens.
    if (own(session.dir) / "frames").exists()? { frames = (own(session.dir) / "frames").read_text()?.lines()[1..] }
    if frames.len() >= expected.len() { break }
    time.sleep(POLL)
  }
  let shown = [if index >= frames.len() { "missing" } else if frames[index] == expected[index] { "ok" } else { f"other {frames[index]}" } for index in range(expected.len())]
  Ok(f"frames: {shown.join(" ")}{if frames.len() > expected.len() { f" and {frames.len() - expected.len()} more" } else { "" }}")
}

## Ends the monitor and everything it started.
export proc close(session: Session) -> Result[Unit, Error] {
  if finished(session, 0)? == null {
    let _ = process.kill_group(session.pid, "KILL")
    let _ = finished(session, 200)?
  }
  for fd in [session.input, session.wire] { unix.close_fd(fd) }
}

proc connect(session: Session) -> Result[Int] {
  let deadline = time.monotonic()? + 30000000000
  while time.monotonic()? < deadline {
    if session.api.exists()? { if let Ok(fd) = unix.connect_stream(session.api, 1s) { return Ok(fd) } }
    fail f"the monitor ended before it opened its API socket: {errors(session)?.trim()}" if (own(session.dir) / "status").exists()?
    time.sleep(POLL)
  }
  fail "the API socket did not appear"
}

## A reply as status and body, for a caller that checks the body itself.
export type Answer = {status: Int, body: Str}

## Reads one answer from an open connection, bounded in time and size.
export proc hear(fd: Int, ms = 10000, bound = 65536) -> Result[Answer?, Error] {
  receive(fd, time.monotonic()? + ms * 1000000, bound:)
}

## Sends a request on a fresh connection and returns its status and body.
export proc attend(session: Session, request: Request, ms = 10000) -> Result[Answer?, Error] {
  let fd = ask(session, Send(request))?
  defer unix.close_fd(fd)?
  hear(fd, ms:)
}

proc receive(fd: Int, deadline: Int, bound: Int? = null) -> Result[Answer?] {
  var data = b""
  while time.monotonic()? < deadline {
    let ready = unix.poll_fds([{fd, events: ["readable"]}], timeout: 100ms)?
    if ready.is_empty() { continue }
    let part = unix.read_fd(fd, 65536) ?? b""
    data = bytes.concat([data, part])
    if let limit = bound { fail "oversized API reply" if data.len() > limit + 65536 }
    let text = data.decode_lossy()
    if let split = text.find("\r\n\r\n") {
      let head = text[..split].lines()
      let body = text[split + 4..]
      let status = head[0].split(" ")[1].parse_int()?
      let bodyless = status == 204 or (status >= 100 and status < 200)
      if let limit = bound {
        let raw = data[split + 4..]
        let values = collect {
          for line in head {
            if line.lower().starts_with("content-length:") {
              let colon = line.find(":") ?? 0
              yield line[colon + 1..].trim()
            }
          }
        }
        fail f"conflicting content-length in {head[0]}" if values.len() > 1
        fail "body on a bodyless reply" if bodyless and !raw.is_empty()
        if values.is_empty() {
          fail f"missing content-length in {head[0]}" unless bodyless
          if bodyless { return Ok(Answer(status:, body: "")) }
        } else {
          fail f"invalid content-length {values[0]}" unless rx"^[0-9]+$".matches(values[0])
          let count = values[0].parse_int()?
          fail "oversized API body" if count > limit
          fail "oversized API body" if raw.len() > limit or raw.len() > count
          if raw.len() == count { return Ok(Answer(status:, body: raw.decode_lossy())) }
        }
      } else {
        let length = [line.split(":")[1].trim().parse_int()? for line in head if line.lower().starts_with("content-length:")]
        if length.is_empty() or bytes.from_text(body).len() >= length[0] {
          return Ok(Answer(status: head[0].split(" ")[1].parse_int()?, body:))
        }
      }
    }
    return Ok(null) when part.is_empty()
  }
  Ok(null)
}

pure shape(value: Any) -> Str {
  match value.require(Map[Any]) {
    Ok(fields) => "{" + fields.keys().join(" ") + "}"
    Err(_) => "value"
  }
}

# A fault carries prose; only its presence is part of the contract.
# The versions and the program name are the identity of a monitor, not a result.
pure canonical(value: Any) -> Result[Str] {
  match value.require(Map[Any]) {
    Ok(fields) => {
      let keys = fields.keys() |> sort |> collect
      let parts = [f"{key}={if key in IDENTITY { "<identity>" } else { json.encode(fields.get(key)?)? }}" for key in keys]
      Ok(f"{{{parts.join(" ")}}}")
    }
    Err(_) => json.encode(value)
  }
}

proc describe(reply: Answer?) -> Result[Str] {
  guard let answer = reply else { return Ok("closed") }
  let body = answer.body.trim()
  if body == "" { return Ok(f"{answer.status}") }
  if answer.status >= 400 { return Ok(f"{answer.status} {shape(json.decode(body) ?? {})}") }
  Ok(f"{answer.status} {canonical(json.decode(body)?)?}")
}

## Sends bytes to the API in pieces and describes the answer. A monitor that
## refuses an oversized body answers and closes while the client still writes;
## the refused write then still has the answer buffered to read.
export proc exchange(session: Session, pieces: List[Str]) -> Result[Str, Error] {
  let fd = connect(session)?
  defer unix.close_fd(fd)?
  var refused = false
  for index in range(pieces.len()) {
    if index > 0 { time.sleep(20ms) }
    if let Err(_) = unix.write_all_fd(fd, bytes.from_text(pieces[index])) {
      refused = true
      break
    }
  }
  let deadline = time.monotonic()? + (if refused { 500000000 } else { 10000000000 })
  describe(receive(fd, deadline)?)
}

## The bytes of a request.
export pure encode(request: Request) -> Str {
  let head = f"{request.method} {request.path} HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\n"
  if let body = request.body {
    f"{head}Content-Type: application/json\r\nContent-Length: {bytes.from_text(body).len()}\r\n\r\n{body}"
  } else {
    f"{head}\r\n"
  }
}

## Sends a request to the API and returns the connection without waiting for the answer.
export proc ask(session: Session, step: Step) -> Result[Int, Error] {
  let pieces = match step {
    Send(request) => [encode(request)]
    Raw(pieces) => pieces
    Drop(pieces) => pieces
    else => { fail "not a request" }
  }
  let fd = connect(session)?
  for piece in pieces { unix.write_all_fd(fd, bytes.from_text(piece)) }
  Ok(fd)
}

proc perform(session: Session, step: Step) -> Result[Str?] {
  match step {
    Send(request) => Ok(f"{request.method} {request.path}: {exchange(session, [encode(request)])?}")
    Raw(pieces) => Ok(f"raw: {exchange(session, pieces)?}")
    Drop(_) => {
      unix.close_fd(ask(session, step)?)
      Ok("dropped a connection")
    }
    Absent(text) => {
      time.sleep(150ms)
      Ok(f"{text}: {if text in console(session)? { "printed" } else { "not printed" }}")
    }
    Await(text) => Ok(f"await {text}: {if printed(session, text)? { "ok" } else { "missing" }}")
    Type(text) => {
      unix.write_all_fd(session.input, bytes.from_text(text))
      Ok(null)
    }
    Inject(lines) => {
      for line in lines { unix.write_all_fd(session.wire, bytes.from_text(f"{line}\n")) }
      Ok(null)
    }
    Capture(expected) => Ok(capture(session, expected)?)
    Sleep(ms) => {
      time.sleep(time.millis(ms))
      Ok(null)
    }
    Finish(ms) => {
      let status = finished(session, ms)?
      Ok(if status == null { "still running" } else { f"exit {status ?? 0}" })
    }
    Interrupt(name) => {
      process.kill(monitor(session)?, name)
      Ok(f"signal {name}")
    }
  }
}

## Performs the steps in order and returns their lines.
export proc play(session: Session, steps: List[Step]) -> Result[List[Str], Error] {
  var lines: List[Str] = []
  for step in steps { if let line = perform(session, step)? { lines += [line] } }
  Ok(lines)
}
