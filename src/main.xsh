##! The monitor process: one virtual machine, described by a file or over the API.

use api.arguments
use api.config
use api.routes
use api.server
use contracts.machine
use lifecycle.events
use lifecycle.log
use security.confine

const BAD_CONFIGURATION = 152
const BAD_ARGUMENTS = 153

proc start(options: arguments.Options) -> Result[events.Monitor] {
  let journal = log.change(log.Log(id: options.id), options.log, options.level)?
  let described = if let path = options.configuration { config.decode(path.read_text()?)? } else { machine.Machine() }
  let api = if let path = options.socket { server.open(path)? } else { null }
  let monitor = events.Monitor(
    control: routes.Control(id: options.id, phase: routes.Configuring, machine: {...described, pci: options.pci}),
    server: api, board: null, log: journal, console: true,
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
let monitor = match start(options) {
  Ok(monitor) => monitor
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit BAD_CONFIGURATION
  }
}
confine.enter(grant(monitor))?
match events.serve_events(monitor) {
  Ok(status) => { exit status }
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit 1
  }
}
