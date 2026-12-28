##! The monitor's own messages: one line each in a file the operator named.
##! Guest data and the contents of files never go here.

use contracts.errors

const LEVELS = [["off"], ["error"], ["warning", "warn"], ["info"], ["debug"], ["trace"]]

## How much a message matters.
export enum Severity { Failure, Notice }

## An open log. A null file keeps nothing.
export type Log = {id: Str, file: FsFile? = null, level: Int = 0, show_level: Bool = false, show_origin: Bool = false}

## The rank of a level name in any case.
export pure rank(name: Str) -> Result[Int, Error] {
  for index in range(LEVELS.len()) { return Ok(index) when name.lower() in LEVELS[index] }
  Err(errors.VmmError.Invalid(f"log level {name}"))
}

## Continues with another file or level; null leaves that part as it is. What the
## file held is gone.
export proc change(log: Log, path: Path?, level: Str?, show_level: Bool? = null, show_origin: Bool? = null) -> Result[Log, Error] {
  let chosen = if let name = level { rank(name)? } else { log.level }
  let updated = {...log, level: chosen, show_level: show_level ?? log.show_level, show_origin: show_origin ?? log.show_origin}
  guard let target = path else { return Ok(updated) }
  let file = fs.open_file(target, create: true)?
  if let Err(problem) = file.resize(0) {
    let _ = file.close()
    return Err(problem)
  }
  close(log)
  Ok({...updated, file: file})
}

## Writes a message if the level admits it. A file that takes no more loses the
## message and does not stop the machine.
export proc record(log: Log, severity: Severity, message: Str) {
  let needed = match severity { Failure => 1, Notice => 3 }
  if let file = log.file {
    if log.level >= needed {
      let level = if log.show_level { match severity { Failure => ":ERROR", Notice => ":INFO" } } else { "" }
      let origin = if log.show_origin { ":lifecycle/events.xsh" } else { "" }
      if let Ok(end) = file.size() { let _ = file.write_at(end, f"[{log.id}{level}{origin}] {message.replace("\n", with: " ")}\n") }
    }
  }
}

## Closes the file.
export proc close(log: Log) -> Result[Unit, Error] { if let file = log.file { file.close() } }
