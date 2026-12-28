##! The monitor's own messages: one line each in a file the operator named.
##! Guest data and the contents of files never go here.

use contracts.errors

## The configured threshold.
export enum Level { Off, Errors, Warnings, Info, Debug, Trace }

## How much a message matters.
export enum Severity { Failure, Notice }

## An open log. A null file keeps nothing.
export type Log = {id: Str, file: FsFile? = null, level: Level, show_level: Bool = false, show_origin: Bool = false}

## Parses a CLI or API level, including the two spellings of warning.
export pure threshold(name: Str) -> Result[Level, Error] {
  match name.lower() {
    "off" => Ok(Off)
    "error" => Ok(Errors)
    "warning" => Ok(Warnings)
    "warn" => Ok(Warnings)
    "info" => Ok(Info)
    "debug" => Ok(Debug)
    "trace" => Ok(Trace)
    else => Err(errors.VmmError.Invalid(f"log level {name}"))
  }
}

## Continues with another file or level; null leaves that part as it is. What the
## file held is gone.
export proc change(log: Log, path: Path?, level: Level?, show_level: Bool? = null, show_origin: Bool? = null) -> Result[Log, Error] {
  let updated = {...log, level: level ?? log.level, show_level: show_level ?? log.show_level, show_origin: show_origin ?? log.show_origin}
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
export proc record(log: Log, severity: Severity, message: Str, source = "lifecycle/events.xsh") {
  let enabled = match log.level {
    Off => false
    Errors => severity == Failure
    Warnings => severity == Failure
    Info => true
    Debug => true
    Trace => true
  }
  if let file = log.file {
    if enabled {
      let level = if log.show_level { match severity { Failure => ":ERROR", Notice => ":INFO" } } else { "" }
      let origin = if log.show_origin { f":{source}" } else { "" }
      if let Ok(end) = file.size() { let _ = file.write_at(end, f"[{log.id}{level}{origin}] {message.replace("\n", with: " ")}\n") }
    }
  }
}

## Report a cleanup failure without replacing the primary operation's result.
export proc cleanup(log: Log, operation: Str, problem: Error, source: Str) {
  let detail = if let number = problem.errno { f" (errno {number})" } else { "" }
  record(log, Failure, f"{operation} failed{detail}: {problem.message}", source:)
}

## Closes the file.
export proc close(log: Log) -> Result[Unit, Error] { if let file = log.file { file.close() } }
