##! The event loop. One thread owns all state: processors run in the kernel and
##! wake the loop with their exits, like the console, the API and the devices.

use api.http
use api.routes
use api.server
use contracts.device
use contracts.errors
use devices.serial.uart
use host.kvm
use lifecycle.board
use lifecycle.bus
use lifecycle.devices
use lifecycle.log
use snapshot.control.control
use snapshot.store.slots

const CONSOLE = 0
const REBOOTED = 0
const FAILED = 1

## The monitor between two events.
export type Monitor = {control: routes.Control, server: server.Server?, board: board.Board?, log: log.Log, console: Bool, snapshots: slots.Grant = slots.Missing}

type Wait = {fd: Int, events: List[Str]}

type Turned = {monitor: Monitor, status: Int? = null}

proc emit(monitor: Monitor, turn: board.Turn) -> Result[Turned] {
  if let problem = turn.activation_error { log.record(monitor.log, log.Failure, f"device activation failed: {problem.message}") }
  if !turn.output.is_empty() {
    io.write_stdout_bytes(turn.output)
    io.flush_stdout()
  }
  let status = match turn.action { device.Continue => null, device.Reset => REBOOTED, device.Shutdown => FAILED }
  Ok(Turned(monitor: {...monitor, board: turn.board}, status:))
}

pure same(monitor: Monitor) -> Turned { Turned(monitor:) }

pure running(monitor: Monitor) -> Bool { monitor.control.phase == routes.Running }

pure interests(machine: board.Board, index: Int) -> List[device.Interest] {
  if !bus.active(machine.bus, index) { return [] }
  devices.interests(machine.slots[index].model, bus.queues(machine.bus, index))
}

proc waits(monitor: Monitor) -> Result[List[Wait]] {
  var entries: List[Wait] = []
  if let api = monitor.server { entries += server.interests(api) }
  if running(monitor) {
    if let machine = monitor.board {
      for vcpu in machine.vm.vcpus {
        kvm.resume(vcpu)
        entries += [{fd: vcpu.exited, events: ["readable"]}]
      }
      if monitor.console and uart.room(machine.uart) > 0 { entries += [{fd: CONSOLE, events: ["readable"]}] }
      for index in range(machine.slots.len()) { entries += interests(machine, index) }
    }
  }
  Ok(entries)
}

proc console_ready(monitor: Monitor, machine: board.Board) -> Result[Turned] {
  let data = unix.read_fd(CONSOLE, uart.room(machine.uart))?
  if data.is_empty() { return Ok(same({...monitor, console: false})) }
  emit(monitor, board.type_in(machine, data)?)
}

proc device_ready(monitor: Monitor, machine: board.Board, entry: Wait) -> Result[Turned] {
  for index in range(machine.slots.len()) {
    for interest in interests(machine, index) {
      if interest.fd == entry.fd { return emit(monitor, board.device_ready(machine, index, entry.fd, entry.events)?) }
    }
  }
  Ok(same(monitor))
}

proc board_ready(monitor: Monitor, machine: board.Board, entry: Wait) -> Result[Turned] {
  for vcpu in machine.vm.vcpus {
    if vcpu.exited == entry.fd { return emit(monitor, board.handle(machine, vcpu)?) }
  }
  if entry.fd == CONSOLE and monitor.console { return console_ready(monitor, machine) }
  device_ready(monitor, machine, entry)
}

proc api_ready(monitor: Monitor, api: server.Server, entry: Wait) -> Result[Turned] {
  let polled = server.ready(api, entry.fd)?
  var turned = same({...monitor, server: polled.server})
  for pending in polled.requests { if turned.status == null { turned = serve(turned.monitor, pending)? } }
  Ok(turned)
}

proc serve(monitor: Monitor, pending: server.Pending) -> Result[Turned] {
  guard let native = routes.snapshot(pending.request) else {
    return Ok(same(answer(monitor, pending, routes.refused(400, "invalid_request"))?))
  }
  if let operation = native { return snapshot(monitor, pending, operation) }
  let handled = routes.handle(monitor.control, pending.request)?
  let before = {...monitor, control: handled.control}
  match handled.decision {
    routes.Reply(response) => Ok(same(answer(before, pending, response)?))
    routes.Perform(effect) => {
      let outcome = perform(before, effect)
      let after = outcome ?? before
      let failure = match outcome { Ok(_) => null, Err(problem) => problem.message }
      let terminal = match outcome { Ok(_) => false, Err(problem) => problem is errors.BuildFailure.Pinned }
      let completed = routes.completed(after.control, effect, failure, terminal)?
      let answered = answer({...after, control: completed.control}, pending, completed.response, completed.ends)?
      Ok(Turned(monitor: answered, status: if completed.ends { FAILED } else { null }))
    }
  }
}

pure refusal(problem: Error) -> http.Response {
  let number = problem.errno ?? 0
  if problem is slots.Failure.Uncertain { return routes.refused(500, "publication_uncertain") }
  if problem is slots.Failure.Denied or number in [1, 13, 40] { return routes.refused(403, "denied") }
  if problem is slots.Failure.Absent { return routes.refused(404, "absent") }
  if problem is slots.Failure.Conflict or number == 17 { return routes.refused(409, "conflict") }
  if problem is slots.Failure.Unavailable or number in [37, 38, 95] { return routes.refused(501, "unsupported") }
  if problem is errors.VmmError.Unsupported { return routes.refused(422, "incompatible") }
  if problem is errors.VmmError.Invalid { return routes.refused(422, "malformed") }
  routes.refused(500, "io_error")
}

## Installs an admitted native load without resuming any processor.
export proc restore(monitor: Monitor, dir: Path, name: Str, expected: Str) -> Result[Monitor, Error] {
  let restored = slots.load(dir, name, expected)?
  Ok({...monitor, board: restored, control: {...monitor.control, machine: restored.machine, phase: routes.Paused}})
}

proc snapshot(monitor: Monitor, pending: server.Pending, operation: routes.Operation) -> Result[Turned] {
  if !routes.allowed(monitor.control, operation) {
    let response = if monitor.snapshots is slots.Missing { routes.refused(403, "denied") } else { routes.refused(409, "conflict") }
    return Ok(same(answer(monitor, pending, response)?))
  }
  var after = monitor
  let result = try {
    let dir = slots.directory(monitor.snapshots)?
    match operation {
      routes.Restore(name, expected) => {
        after = restore(monitor, dir, name, expected)?
        http.Response(status: 204)
      }
      routes.Inspect(name) => routes.answer({generation: slots.generation(dir, name)?})
      routes.Publish(name, prior) => {
        guard let source = monitor.board else { return Err(errors.VmmError.State("missing paused board")) }
        routes.answer({generation: slots.publish(dir, name, prior, source)?})
      }
    }
  }
  if let Err(problem) = result {
    let terminal = operation is routes.Restore(_, _)
    let response = refusal(problem)
    let answered = answer(monitor, pending, response, terminal)?
    return Ok(Turned(monitor: answered, status: if terminal { FAILED } else { null }))
  }
  let answered = answer(after, pending, result?)
  if let Err(problem) = answered {
    if operation is routes.Restore(_, _) {
      if let restored = after.board { board.destroy(restored)? }
    }
    return Err(problem)
  }
  Ok(same(answered?))
}

proc answer(monitor: Monitor, pending: server.Pending, response: http.Response, terminal = false) -> Result[Monitor] {
  let severity = if response.status >= 400 { log.Failure } else { log.Notice }
  log.record(monitor.log, severity, f"{pending.request.method} {pending.request.path}: {response.status}")
  guard let api = monitor.server else { return Ok(monitor) }
  Ok({...monitor, server: server.answer(api, pending.fd, response, terminal)?})
}

## Stops every processor with no exit left to handle.
export proc quiesce(monitor: Monitor) -> Result[Monitor, Error] {
  var current = monitor
  while true {
    guard let machine = current.board else { return Err(errors.VmmError.State("the machine has not started")) }
    if kvm.stop(machine.vm)? { return Ok(current) }
    for vcpu in machine.vm.vcpus {
      if let now = current.board { current = emit(current, board.handle(now, vcpu)?)?.monitor }
    }
  }
  Ok(current)
}

## Performs an effect of the API. The phase changes in routes.completed.
export proc perform(monitor: Monitor, effect: routes.Effect) -> Result[Monitor, Error] {
  match effect {
    routes.Start => Ok({...monitor, board: board.build(monitor.control.machine)?})
    routes.Pause => quiesce(monitor)
    routes.Resume => Ok(monitor)
    routes.Create(files) => {
      guard let machine = monitor.board else { return Err(errors.VmmError.State("the machine has not started")) }
      Ok({...monitor, board: control.create(machine, files)?})
    }
    routes.Load(files) => {
      if files.backend != routes.File { return Err(errors.VmmError.Unsupported("snapshot memory backend")) }
      let machine = control.load(files)?
      Ok({...monitor, board: machine, control: {...monitor.control, machine: machine.machine}})
    }
    routes.ReplaceDrive(change) => {
      guard let machine = monitor.board else { return Err(errors.VmmError.State("the machine has not started")) }
      let replaced = board.replace_drive(machine, change.id, change.path, monitor.log)?
      let updated = {...monitor, board: replaced.board, control: {...monitor.control, machine: replaced.board.machine}}
      if let Err(problem) = devices.close(replaced.previous) {
        log.cleanup(updated.log, "closing retired backing", problem, "lifecycle/events.xsh")
      }
      Ok(updated)
    }
    routes.ChangeLog(change) => Ok({...monitor, log: log.change(monitor.log, change.path, change.level, change.show_level, change.show_origin)?})
  }
}

proc turn(monitor: Monitor, entry: Wait) -> Result[Turned] {
  if let api = monitor.server {
    for interest in server.interests(api) { if interest.fd == entry.fd { return api_ready(monitor, api, entry) } }
  }
  if !running(monitor) { return Ok(same(monitor)) }
  guard let machine = monitor.board else { return Ok(same(monitor)) }
  board_ready(monitor, machine, entry)
}

## The monitor and the descriptors ready after one poll.
export type Polled = {monitor: Monitor, ready: List[device.Interest]}

## Revisit at most one queue before checking the other event sources.
export proc poll_turn(start: Monitor) -> Result[Polled, Error] {
  var monitor = start
  var again = false
  if running(monitor) {
    if let machine = monitor.board {
      let next = board.serve_pending(machine)?
      monitor = {...monitor, board: next}
      again = !next.pending.is_empty()
    }
  }
  let entries = waits(monitor)?
  let ready = if again { unix.poll_fds(entries, timeout: 0ms)? } else { unix.poll_fds(entries)? }
  Ok({monitor, ready})
}

## Serves events until the machine ends and returns the exit status.
export proc serve_events(start: Monitor) -> Result[Int, Error] {
  var monitor = start
  defer close(monitor)?
  while true {
    let polled = poll_turn(monitor)?
    monitor = polled.monitor
    for entry in polled.ready {
      let turned = turn(monitor, entry)?
      monitor = turned.monitor
      if let status = turned.status { return Ok(status) }
    }
  }
  Ok(FAILED)
}

proc close(monitor: Monitor) {
  var cleanup: List[Error] = []
  if let machine = monitor.board {
    if let Err(problem) = board.destroy(machine) { cleanup += [problem] }
  }
  if let slots.Directory(fd) = monitor.snapshots {
    if let Err(problem) = unix.close_fd(fd) { cleanup += [problem] }
  }
  if let api = monitor.server {
    if let Err(problem) = server.close(api) { cleanup += [problem] }
  }
  if let Err(problem) = log.close(monitor.log) { cleanup += [problem] }
  if cleanup.is_empty() { return Ok(()) }
  if cleanup.len() == 1 { return Err(cleanup[0]) }
  Err(errors.VmmError.Host(errors.combined(cleanup[0], cleanup[1..])), cause: cleanup[0])
}
