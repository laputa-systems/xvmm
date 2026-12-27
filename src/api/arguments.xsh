##! The command line: the subset of Firecracker's options this monitor supports.

use contracts.errors

## The default API socket.
export const SOCKET = p"/run/firecracker.socket"

const LEVELS = ["off", "error", "warning", "info", "debug", "trace"]
const VALUED = ["--api-sock", "--id", "--config-file", "--log-path", "--level"]

## What the operator asked for.
export type Options = {
  socket: Path? = SOCKET,
  id: Str = "anonymous-instance",
  configuration: Path? = null,
  pci: Bool = false,
  log: Path? = null,
  level: Str = "Info",
  version: Bool = false,
}

## Reads the arguments after the program name.
export pure parse(words: List[Str]) -> Result[Options, Error] {
  var options = Options()
  var at = 0
  while at < words.len() {
    let word = words[at]
    at += 1
    if word == "--no-api" {
      options = {...options, socket: null}
    } else if word == "--enable-pci" {
      options = {...options, pci: true}
    } else {
      return Err(errors.VmmError.Invalid(f"argument {word} needs a value")) if word in VALUED and at >= words.len()
      let value = if at < words.len() { words[at] } else { "" }
      at += 1
      match word {
        "--api-sock" => { options = {...options, socket: fp"{value}"} }
        "--id" => { options = {...options, id: value} }
        "--config-file" => { options = {...options, configuration: fp"{value}"} }
        "--log-path" => { options = {...options, log: fp"{value}"} }
        "--level" => {
          return Err(errors.VmmError.Invalid(f"log level {value}")) unless value.lower() in LEVELS
          options = {...options, level: value}
        }
        else => { return Err(errors.VmmError.Unsupported(f"argument {word}")) }
      }
    }
  }
  return Err(errors.VmmError.Invalid("--no-api needs --config-file")) if options.socket == null and options.configuration == null
  Ok(options)
}
