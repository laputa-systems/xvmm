##! The monitor process: one virtual machine, described by a file or over the API.

use api.arguments
use api.config
use api.routes
use api.server
use contracts.errors
use contracts.machine
use lifecycle.board
use lifecycle.events
use lifecycle.log
use platform.hvf.arm64
use security.confine
use snapshot.store.slots

const FAILED = 1
const BAD_ID = 134
const BAD_CONFIGURATION = 152
const BAD_ARGUMENTS = 153

# What the arguments name on the host.
type Opened = {journal: log.Log, text: Str?, api: server.Server?}

const MAX_CONFIG = 1048576

proc configuration(path: Path) -> Result[Str] {
  let file = fs.open_file(path.resolve()?, writable: false)?
  defer file.close()?
  let size = file.size()?
  fail "configuration exceeds 1 MiB" if size > MAX_CONFIG
  let bytes = file.read_at(0, size + 1)?
  fail "configuration changed while reading" unless bytes.len() == size
  bytes.utf8()
}

proc acquire(options: arguments.Options) -> Result[Opened] {
  let text = if let path = options.configuration { configuration(path)? } else { null }
  let journal = log.change(log.Log(id: options.id, level: log.Off), options.log, log.threshold(options.level)?)?
  var api: server.Server? = null
  if let path = options.socket {
    api = match server.open(path, options.payload) {
      Ok(opened) => opened
      Err(problem) => {
        if let Err(failure) = log.close(journal) {
          return Err(errors.VmmError.Host(errors.combined(problem, [failure])), cause: problem)
        }
        return Err(problem)
      }
    }
  }
  Ok(Opened(journal:, text:, api:))
}

proc start(options: arguments.Options, opened: Opened) -> Result[events.Monitor] {
  let described = if let text = opened.text { config.decode(text)? } else { machine.Machine() }
  let monitor = events.Monitor(
    control: routes.Control(id: options.id, phase: routes.Configuring, machine: {...described, pci: options.pci}),
    server: opened.api, board: null, log: opened.journal, console: true,
  )
  if options.configuration == null { return Ok(monitor) }
  let built = events.perform(monitor, routes.Start)?
  Ok({...built, control: {...built.control, phase: routes.Running}})
}

# With an API every device can still be added.
pure grant(monitor: events.Monitor) -> confine.Grant {
  let api = monitor.server != null
  let description = monitor.control.machine
  confine.Grant(api:, network: api or ! description.interfaces.is_empty(), vsock: api or description.vsock != null, snapshots: api)
}

# The harness starts every monitor with an inherited descriptor open beside the
# standard streams; the monitor keeps only what it opens itself. Descriptors
# belong to the process and threads share the table, so par-map workers close
# the listed numbers and the script thread keeps only its own sequence. A
# monitor that cannot list its descriptors leaves them unknown and stops
# rather than runs with them. unix.close_fd does not report a failed close(2),
# so every number is inspected again after closing and a number that is still
# open stops the monitor. A number that is not open is skipped; any other
# failure to inspect or close stops the monitor.
pure absent_descriptor(problem: Error) -> Bool { problem.message.ends_with("(os error 9)") }

proc close_open(number: Int) -> Result[Unit, Error] {
  match unix.fd_info(number) {
    Ok(_) => {
      match unix.close_fd(number) {
        Ok(_) => {
          match unix.fd_info(number) {
            Ok(_) => Err(error.failure(f"inherited descriptor {number} remained open"))
            Err(problem) => if absent_descriptor(problem) { Ok(()) } else { Err(problem) }
          }
        }
        Err(problem) => if absent_descriptor(problem) { Ok(()) } else { Err(problem) }
      }
    }
    Err(problem) => if absent_descriptor(problem) { Ok(()) } else { Err(problem) }
  }
}

proc close_inherited() -> Result[Unit, Error] {
  var numbers: List[Int] = []
  # Apple Silicon has no /proc: every descriptor number above the standard
  # streams up to the open-file soft limit is inspected instead, and one that
  # is absent is skipped. Without a finite limit the descriptors are unknown and
  # the monitor stops.
  match fs.children(p"/proc/self/fd") {
    Ok(entries) => {
      for entry in entries {
        let name = entry.path.display().split("/")[-1]
        match name.parse_int() {
          Ok(number) => if number > 2 { numbers += [number] }
          else => {}
        }
      }
    }
    Err(_) => {
      var limit: Int? = null
      for item in process.rlimits()? {
        if item.resource == "nofile" { limit = item.soft }
      }
      guard let bound = limit else { return Err(error.failure("no open-file limit to scan inherited descriptors")) }
      for number in range(3, bound) { numbers += [number] }
    }
  }
  let settled = numbers |> par-map(jobs: 2, settle: true) { |number| close_open(number)? } |> collect
  for item in settled { let _ = item? }
  Ok(())
}

# The operator stops the monitor as any other process.
process.set_signal_action("TERM", "default")
# On Linux the parent-death signal ends the monitor with its parent, so a
# killed supervisor cannot leave a guest running. The second check rejects a
# parent that died before the signal was armed unless it was already gone at
# the first read, which no in-process call can detect.
proc guard_parent() -> Result[Unit, Error] {
  let parent = process.parent_pid()?
  linux.set_parent_death_signal(9)?
  if parent != 1 and process.parent_pid()? != parent { return Err(error.failure("the parent process died")) }
  Ok(())
}
if let Err(problem) = close_inherited() {
  eprint f"xvmm: {problem.message}"
  exit FAILED
}
let darwin = system.uname()?.sysname == "Darwin"
if !darwin {
  if let Err(problem) = guard_parent() {
    eprint f"xvmm: {problem.message}"
    exit FAILED
  }
}
let options = match arguments.parse(args) {
  Ok(options) => options
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit BAD_ARGUMENTS
  }
}
if let message = options.message {
  print (message)
  exit 0
}
if ! rx"^[A-Za-z0-9-]{1,64}$".matches(options.id) {
  eprint "xvmm: an ID has 1 to 64 letters, digits and hyphens"
  exit BAD_ID
}
# Apple Silicon runs the arm64 monitor on Hypervisor.framework instead of KVM.
if darwin {
  let status = match arm64.serve(options) {
    Ok(code) => code
    Err(problem) => {
      eprint f"xvmm: {problem.message}"
      if problem is errors.VmmError.Invalid or problem is errors.VmmError.Unsupported { BAD_CONFIGURATION } else { FAILED }
    }
  }
  exit status
}
let opened = match acquire(options) {
  Ok(opened) => opened
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit if problem is errors.VmmError.Invalid { BAD_CONFIGURATION } else { FAILED }
  }
}
let monitor = match start(options, opened) {
  Ok(monitor) => monitor
  Err(problem) => {
    var cleanup: List[Error] = []
    if let api = opened.api {
      if let Err(failure) = server.close(api) { cleanup += [failure] }
    }
    if let Err(failure) = log.close(opened.journal) { cleanup += [failure] }
    eprint f"xvmm: {errors.combined(problem, cleanup)}"
    exit BAD_CONFIGURATION
  }
}
if let Err(problem) = confine.enter(grant(monitor)) {
  var cleanup: List[Error] = []
  if let machine = monitor.board {
    if let Err(failure) = board.destroy(machine) { cleanup += [failure] }
  }
  if let api = monitor.server {
    if let Err(failure) = server.close(api) { cleanup += [failure] }
  }
  if let Err(failure) = log.close(monitor.log) { cleanup += [failure] }
  eprint f"xvmm: {errors.combined(problem, cleanup)}"
  exit FAILED
}
let snapshots = slots.acquire(options.snapshots)
match events.serve_events({...monitor, snapshots}) {
  Ok(status) => { exit status }
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit FAILED
  }
}
