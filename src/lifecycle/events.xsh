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
use lifecycle.devices
use snapshot.control.control

const CONSOLE = 0

## The monitor between two events.
export type Monitor = {control: routes.Control, server: server.Server?, board: board.Board?, console: Bool}

type Wait = {fd: Int, events: List[Str]}

type Turned = {monitor: Monitor, action: device.Action}

proc emit(monitor: Monitor, turn: board.Turn) -> Result[Turned] {
  if !turn.output.is_empty() {
    io.write_stdout_bytes(turn.output)
    io.flush_stdout()
  }
  Ok(Turned(monitor: {...monitor, board: turn.board}, action: turn.action))
}

pure same(monitor: Monitor) -> Turned { Turned(monitor:, action: device.Continue) }

pure running(monitor: Monitor) -> Bool { monitor.control.phase == routes.Running }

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
      for slot in machine.slots { entries += devices.interests(slot.model, slot.transport.queues) }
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
    let slot = machine.slots[index]
    for interest in devices.interests(slot.model, slot.transport.queues) {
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
  for pending in polled.requests { turned = serve(turned.monitor, pending)? }
  Ok(turned)
}

proc serve(monitor: Monitor, pending: server.Pending) -> Result[Turned] {
  let handled = routes.handle(monitor.control, pending.request)?
  match handled.decision {
    routes.Reply(response) => {
      Ok(same({...monitor, control: handled.control, server: answer(monitor, pending.fd, response)?}))
    }
    routes.Perform(effect) => {
      let outcome = perform({...monitor, control: handled.control}, effect)
      let after = outcome ?? {...monitor, control: handled.control}
      let failure = match outcome { Ok(_) => null, Err(problem) => problem.message }
      let completed = routes.completed(after.control, effect, failure)?
      Ok(same({...after, control: completed.control, server: answer(after, pending.fd, completed.response)?}))
    }
  }
}

proc answer(monitor: Monitor, fd: Int, response: http.Response) -> Result[server.Server?] {
  if let api = monitor.server { Ok(server.answer(api, fd, response)?) } else { Ok(null) }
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
      let machine = control.load(files)?
      Ok({...monitor, board: machine, control: {...monitor.control, machine: machine.machine}})
    }
    routes.ReplaceDrive(_) => Err(errors.VmmError.Unsupported("replacing a drive"))
    routes.CtrlAltDel => Err(errors.VmmError.Unsupported("SendCtrlAltDel"))
  }
}

proc turn(monitor: Monitor, entry: Wait) -> Result[Turned] {
  if let api = monitor.server {
    for interest in server.interests(api) { if interest.fd == entry.fd { return api_ready(monitor, api, entry) } }
  }
  guard let machine = monitor.board else { return Ok(same(monitor)) }
  board_ready(monitor, machine, entry)
}

## Serves events until the guest ends the machine.
export proc serve_events(start: Monitor) -> Result[Unit, Error] {
  var monitor = start
  defer close(monitor)?
  while true {
    for entry in unix.poll_fds(waits(monitor)?)? {
      let turned = turn(monitor, entry)?
      monitor = turned.monitor
      if turned.action != device.Continue { return Ok() }
    }
  }
}

proc close(monitor: Monitor) {
  if let machine = monitor.board { board.destroy(machine) }
  if let api = monitor.server { server.close(api) }
}
