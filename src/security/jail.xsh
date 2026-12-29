##! Runs a monitor that can reach one directory and nothing else of the host:
##! jail.xsh -- --id ID --dir DIR [--resource-limit NAME=VALUE]... [--network] -- WORDS...
##!
##! ID has 1 to 64 letters, digits and hyphens. DIR is an absolute path of an
##! existing directory, not of a symbolic link, and becomes the working directory.
##! NAME is fsize, the largest file in bytes, or no-file, the number of open
##! descriptors. WORDS are the arguments of the monitor, which receives ID too.
##!
##! The monitor replaces this process, so it keeps the process ID and the exit
##! status. It can open files beneath DIR, its own runtime, source and
##! descriptor directory read-only, /dev/kvm, /dev/shm, where guest memory has
##! a file until it is mapped, and with --network /dev/net/tun. It can create
##! Unix sockets only.
##! Wrong arguments end with status 153 before anything starts.

use contracts.errors

const BAD_ARGUMENTS = 153
const LIMITS = ["fsize", "no-file"]

type Limit = {name: Str, value: Int}

type Request = {id: Str, dir: Path, limits: List[Limit], network: Bool, words: List[Str]}

pure limit(text: Str) -> Result[Limit] {
  let parts = text.split("=")
  return Err(errors.VmmError.Invalid(f"resource limit {text}")) if parts.len() != 2 or parts[0] not in LIMITS or ! rx"^[0-9]+$".matches(parts[1])
  Ok(Limit(name: parts[0], value: parts[1].parse_int()?))
}

pure parse(all: List[Str]) -> Result[Request] {
  var id = ""
  var dir = ""
  var limits: List[Limit] = []
  var network = false
  var at = 0
  while at < all.len() and all[at] != "--" {
    let word = all[at]
    if word == "--network" {
      network = true
      at += 1
      continue
    }
    return Err(errors.VmmError.Invalid(f"argument {word} needs a value")) if at + 1 >= all.len()
    let value = all[at + 1]
    at += 2
    match word {
      "--id" => { id = value }
      "--dir" => { dir = value }
      "--resource-limit" => { limits += [limit(value)?] }
      else => { return Err(errors.VmmError.Invalid(f"argument {word}")) }
    }
  }
  return Err(errors.VmmError.Invalid("--id needs 1 to 64 letters, digits and hyphens")) unless rx"^[A-Za-z0-9-]{1,64}$".matches(id)
  return Err(errors.VmmError.Invalid("--dir needs an absolute path")) unless dir.starts_with("/")
  Ok(Request(id:, dir: fp"{dir}", limits:, network:, words: all[at + 1..]))
}

proc plan(request: Request) -> Result[Command] {
  return Err(errors.VmmError.Invalid(f"{request.dir.display()} is not a directory")) unless request.dir.metadata()?.kind == "dir"
  let runtime = applet.current_exe()?
  let source = process.script_path()?.resolve()?.parent().parent()
  let command = process.command_argv(
    runtime.display(), [runtime.display(), (source / "main.xsh").display(), "--", "--id", request.id, @request.words], cwd: request.dir,
  )
  let devices = [p"/dev/kvm", p"/dev/shm", @(if request.network { [p"/dev/net/tun"] } else { [] })]
  Ok(process.with_confinement(command, read: [runtime, source, p"/proc/self/fd"], write: [request.dir, @devices], tcp: false))
}

proc prepare(all: List[Str]) -> Result[Command] {
  let request = parse(all)?
  let command = plan(request)?
  for {name, value} in request.limits { process.set_rlimit(if name == "fsize" { "fsize" } else { "nofile" }, soft: value, hard: value) }
  Ok(command)
}

match prepare(args) {
  Ok(command) => {
    if let Err(problem) = unix.exec(command) {
      eprint f"xvmm: {problem.message}"
      exit 1
    }
  }
  Err(problem) => {
    eprint f"xvmm: {problem.message}"
    exit BAD_ARGUMENTS
  }
}
