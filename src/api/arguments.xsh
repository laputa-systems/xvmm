##! The command line: the subset of Firecracker's options this monitor supports.

use api.http
use contracts.errors

## The default API socket.
export const SOCKET = p"/run/firecracker.socket"

const VALUED = ["--api-sock", "--snapshot-dir", "--id", "--config-file", "--log-path", "--level", "--http-api-max-payload-size"]

## What the operator asked for. payload is the largest request body, which
## --http-api-max-payload-size sets. message is text to print instead of starting.
export type Options = {
  socket: Path? = SOCKET,
  snapshots: Path? = null,
  id: Str = "anonymous-instance",
  configuration: Path? = null,
  pci: Bool = false,
  log: Path? = null,
  level: Str = "Info",
  payload: Int = http.MAX_BODY,
  message: Str? = null,
}

## Reads the arguments after the program name. It only reads words: the caller
## opens what they name and checks the ID.
export pure parse(words: List[Str]) -> Result[Options, Error] {
  var options = Options()
  var at = 0
  while at < words.len() {
    let word = words[at]
    at += 1
    if word == "--version" {
      return Ok({...options, message: "Firecracker v1.19.0"})
    }
    if word == "--help" {
      return Ok({...options, message: "Usage: firecracker [OPTIONS]"})
    }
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
        "--snapshot-dir" => {
          if options.snapshots != null or value.is_empty() { return Err(errors.VmmError.Invalid("snapshot directory")) }
          options = {...options, snapshots: fp"{value}"}
        }
        "--id" => { options = {...options, id: value} }
        "--config-file" => { options = {...options, configuration: fp"{value}"} }
        "--log-path" => { options = {...options, log: fp"{value}"} }
        "--level" => { options = {...options, level: value} }
        "--http-api-max-payload-size" => {
          let size = value.parse_int()?
          return Err(errors.VmmError.Invalid("the payload size is invalid")) if size < 0
          options = {...options, payload: size}
        }
        else => { return Err(errors.VmmError.Unsupported(f"argument {word}")) }
      }
    }
  }
  return Err(errors.VmmError.Invalid("--no-api needs --config-file")) if options.socket == null and options.configuration == null
  Ok(options)
}
