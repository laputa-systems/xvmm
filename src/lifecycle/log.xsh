##! The monitor's own messages: one line each in a file the operator named.
##! Guest data and the contents of files never go here.

use contracts.errors

const LEVELS = [["off"], ["error"], ["warning", "warn"], ["info"], ["debug"], ["trace"]]

## How much a message matters.
export enum Severity { Failure, Notice }

## An open log. A null file keeps nothing.
export type Log = {id: Str, file: Int? = null, level: Int = 0}

## The rank of a level name in any case.
export pure rank(name: Str) -> Result[Int, Error] {
  for index in range(LEVELS.len()) { return Ok(index) when name.lower() in LEVELS[index] }
  Err(errors.VmmError.Invalid(f"log level {name}"))
}

## Continues with another file or level; null leaves that part as it is.
export proc change(log: Log, path: Path?, level: Str?) -> Result[Log, Error] {
  let chosen = if let name = level { rank(name)? } else { log.level }
  guard let target = path else { return Ok({...log, level: chosen}) }
  if ! target.exists()? { target.write("") }
  let file = unix.open_fd(target, write: true, flags: ["append"])?
  close(log)
  Ok({...log, file, level: chosen})
}

## Writes a message if the level admits it.
export proc record(log: Log, severity: Severity, message: Str) -> Result[Unit, Error] {
  let needed = match severity { Failure => 1, Notice => 3 }
  if let file = log.file {
    if log.level >= needed { unix.write_all_fd(file, bytes.from_text(f"[{log.id}] {message.replace("\n", with: " ")}\n")) }
  }
}

## Closes the file.
export proc close(log: Log) -> Result[Unit, Error] { if let file = log.file { unix.close_fd(file) } }
