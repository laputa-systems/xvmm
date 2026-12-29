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

# The operator stops the monitor as any other process.
process.set_signal_action("TERM", "default")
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
