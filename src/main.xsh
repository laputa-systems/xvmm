##! The monitor process: one virtual machine, described by a file or over the API.

use api.arguments
use api.config
use api.routes
use api.server
use contracts.machine
use lifecycle.events

const BAD_CONFIGURATION = 152
const BAD_ARGUMENTS = 153

proc start(options: arguments.Options) -> Result[events.Monitor] {
  let described = if let path = options.configuration { config.decode(path.read_text()?)? } else { machine.Machine() }
  let api = if let path = options.socket { server.open(path)? } else { null }
  let monitor = events.Monitor(
    control: routes.Control(id: options.id, phase: routes.Configuring, machine: {...described, pci: options.pci}),
    server: api, board: null, console: true,
  )
  if options.configuration == null { return Ok(monitor) }
  let built = events.perform(monitor, routes.Start)?
  Ok({...built, control: {...built.control, phase: routes.Running}})
}

let options = match arguments.parse(args) {
  Ok(options) => options
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit BAD_ARGUMENTS
  }
}
let monitor = match start(options) {
  Ok(monitor) => monitor
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit BAD_CONFIGURATION
  }
}
if let Err(problem) = events.serve_events(monitor) {
  eprint f"xvmm: {problem.message}"
  exit 1
}
