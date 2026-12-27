##! Snapshots of a running guest and the monitors that continue them. The
##! operations of a guest say "ready" and wait for a key where it is captured.

use guest
use probe
use session

const PAGE = 4096
const CHUNK = 262144

## Where a guest is captured. It goes on when it receives a byte.
export pure point(name = "ready") -> List[probe.Op] { [probe.say(name), probe.serial_read(ms: 60000)] }

## Starts a machine through the API and lets it reach its first point.
export proc begin(kit: guest.Kit, operations: List[probe.Op], machine: guest.Machine = guest.Machine(), allowance: session.Allowance = {kvm: true, network: false}) -> Result[session.Session, Error] {
  guest.prepare(kit, operations)
  let words = if machine.pci { ["--enable-pci"] } else { [] }
  let running = guest.serve(kit, words:, allowance:)?
  let lines = session.play(running, [@guest.configure(machine)?, session.start(), session.Await("ready")])?
  if lines[-1] != "await ready: ok" {
    session.close(running)
    fail f"the guest did not start: {lines.join(", ")}"
  }
  Ok(running)
}

## Runs a machine to its first point, captures it there and ends the monitor.
export proc take(kit: guest.Kit, operations: List[probe.Op], machine: guest.Machine = guest.Machine(), allowance: session.Allowance = {kvm: true, network: false}) -> Result[Str, Error] {
  let running = begin(kit, operations, machine:, allowance:)?
  let lines = session.play(running, [guest.suspend(), guest.snapshot()])
  session.close(running)
  Ok((lines?).join("\n"))
}

## Loads the snapshot in a new monitor, continues it and returns its report.
export proc resume(kit: guest.Kit, load: session.Step = guest.restore(), more: List[session.Step] = [], words: List[Str] = [], allowance: session.Allowance = {kvm: true, network: false}) -> Result[Str, Error] {
  guest.perform(guest.serve(kit, words:, allowance:)?, [load, @more, guest.proceed(), session.Type("x")])
}

## Captures a machine and continues it once.
export proc cycle(kit: guest.Kit, operations: List[probe.Op], machine: guest.Machine = guest.Machine()) -> Result[Str, Error] {
  let taken = take(kit, operations, machine:)?
  Ok(f"{taken}\n{resume(kit, words: if machine.pci { ["--enable-pci"] } else { [] })?}")
}

## Writes to target the memory of base with the pages that changes holds, and
## returns how many those are. A page of zeros counts as absent.
export proc merge(base: Path, changes: Path, target: Path) -> Result[Int, Error] {
  let old = base.read_bytes()?
  let new = changes.read_bytes()?
  fail f"sizes differ: {old.len()} and {new.len()}" unless old.len() == new.len()
  let nothing = bytes.zero(CHUNK)?
  let empty = bytes.zero(PAGE)?
  var count = 0
  var parts: List[Bytes] = []
  for chunk in range(new.len() / CHUNK) {
    let start = chunk * CHUNK
    if new[start..start + CHUNK] == nothing {
      parts += [old[start..start + CHUNK]]
      continue
    }
    for index in range(CHUNK / PAGE) {
      let at = start + index * PAGE
      let page = new[at..at + PAGE]
      if page != empty { count += 1 }
      parts += [if page == empty { old[at..at + PAGE] } else { page }]
    }
  }
  target.write(bytes.concat(parts))
  Ok(count)
}
