##! Linux slot names are single components below a retained directory descriptor.

use api.routes
use contracts.errors
use lifecycle.board
use lifecycle.devices
use snapshot.control.control
use snapshot.store.image
use snapshot.store.memory

## Failures specific to the grant and publication protocol.
export error Failure = Denied | Absent | Conflict | Unavailable | Uncertain

## An open directory is owned by the monitor for its whole lifetime.
export enum Grant { Missing, Directory(Int), Failed(Error) }

## Pin the operator's directory before serving the first request.
export proc acquire(path: Path?) -> Grant {
  guard let dir = path else { return Missing }
  match unix.open_fd(dir, flags: ["directory", "nofollow"]) {
    Ok(fd) => {
      if let Err(problem) = directory(Directory(fd)) {
        if let Err(cleanup) = unix.close_fd(fd) { return Failed(cleanup) }
        return Failed(problem)
      }
      Directory(fd)
    }
    Err(problem) => Failed(problem)
  }
}

## No request can replace the supervisor's directory by changing a path.
export proc directory(grant: Grant) -> Result[Path, Error] {
  let denied = Failure.Denied("snapshot directory")
  let fd = match grant {
    Directory(value) => value
    Missing => { return Err(denied) }
    Failed(problem) => {
      if (problem.errno ?? 0) in [2, 13, 20, 40] { return Err(denied) }
      return Err(problem)
    }
  }
  let info = unix.fd_stat(fd)?
  if info.kind != "dir" or info.uid != applet.current_euid() or info.mode.bit_and(0o7777) != 0o700 { return Err(denied) }
  let dir = control.PROCESS_FDS / f"{fd}"
  let unsupported = Failure.Unavailable("descriptor-relative snapshot access")
  let current = match fs.stat(dir, follow_symlinks: true) {
    Ok(value) => value
    Err(problem) => {
      if (problem.errno ?? 0) in [2, 13, 20] { return Err(unsupported) }
      return Err(problem)
    }
  }
  if current.dev != info.dev or current.ino != info.ino { return Err(unsupported) }
  Ok(dir)
}

## Only a private regular file may be used as a slot.
export proc owned(uid: Int, mode: Int, links: Int) -> Bool {
  uid == applet.current_euid() and mode.bit_and(0o7777) == 0o600 and links == 1
}

type Identity = {dev: Int, ino: Int}

proc admitted(path: Path) -> Result[Identity, Error] {
  let info = fs.stat(path, follow_symlinks: false)?
  if info.kind != "file" or !owned(info.uid, info.mode, info.nlink) { return Err(Failure.Denied("unsafe slot")) }
  Ok({dev: info.dev, ino: info.ino})
}

## Takes ownership of a reader that raced rename. FsFile exposes identity
## but no owner or mode, so admission needs a matching validated name.
export proc refresh_reader(path: Path, candidate: FsFile) -> Result[FsFile, Error] {
  var file = candidate
  const REOPENS = 3
  for attempt in range(REOPENS + 1) {
    let checked = try { admitted(path)? == file.identity()? }
    if let Ok(matches) = checked { if matches { return Ok(file) } }
    file.close()?
    if let Err(problem) = checked { return Err(problem) }
    if attempt == REOPENS { break }
    file = fs.open_file(path, writable: false)?
  }
  Err(Failure.Conflict("changed slot"))
}

proc opened(path: Path, writable: Bool) -> Result[FsFile, Error] {
  let prior = admitted(path)?
  let file = fs.open_file(path, writable:)?
  let identity = file.identity()
  if let Err(problem) = identity { file.close()?; return Err(problem) }
  if identity? == prior { return Ok(file) }
  if !writable { return refresh_reader(path, file) }
  file.close()?
  Err(Failure.Conflict("changed slot"))
}

proc target(dir: Path, name: Str) -> Result[Path, Error] {
  if !routes.valid_slot(name) { return Err(Failure.Denied("slot name")) }
  Ok(dir / name)
}

proc read(file: FsFile) -> Result[image.Image, Error] {
  let saved = image.verify(file)?
  let _ = control.check(saved.state)?
  Ok(saved)
}

proc reader(path: Path) -> Result[FsFile, Error] {
  if !path.exists(follow_symlinks: false)? { return Err(Failure.Absent("missing snapshot")) }
  opened(path, false)
}

## GET neither checks host CPU capabilities nor acquires devices.
export proc generation(dir: Path, name: Str) -> Result[Str, Error] {
  let file = reader(target(dir, name)?)?
  defer file.close()
  Ok(read(file)?.generation)
}

proc require_prior(path: Path, prior: Str?) -> Result[Unit, Error] {
  if !path.exists(follow_symlinks: false)? {
    if prior == null { return Ok(()) }
  } else {
    let file = opened(path, false)?
    defer file.close()
    if let expected = prior {
      if read(file)?.generation == expected { return Ok(()) }
    }
  }
  Err(Failure.Conflict("snapshot generation"))
}

proc stage(path: Path, generation: Bytes, source: board.Board) -> Result[Unit, Error] {
  for slot in source.slots {
    if let devices.Vsock(socket) = slot.model {
      if !socket.connections.is_empty() or !socket.pending.is_empty() { return Err(Failure.Unavailable("live vsock")) }
    }
  }
  let digest = hash.digest_stream(memory.contents(source.ram), "sha256")?
  let state = match control.save(source, digest.hex()) {
    Ok(saved) => saved
    Err(problem) => {
      if problem is errors.VmmError.Unsupported { return Err(Failure.Unavailable("capture"), cause: problem) }
      return Err(problem)
    }
  }
  let _ = control.check(state)?
  let file = opened(path, true)?
  let writing = try {
    image.write(file, generation, source, state, digest)?
    file.sync()?
  }
  if let Err(cleanup) = file.close() {
    if let Err(problem) = writing { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(cleanup)
  }
  writing
}

## Hold the directory lock through the second precondition check and directory sync.
export proc publish(dir: Path, name: Str, prior: Str?, source: board.Board) -> Result[Str, Error] {
  let path = target(dir, name)?
  let lock = match fs.lock(dir / ".", shared: false, nonblocking: true) {
    Ok(value) => value
    Err(problem) => {
      if problem is WouldBlock { return Err(Failure.Conflict("snapshot writer busy")) }
      return Err(problem)
    }
  }
  defer fs.unlock(lock)
  require_prior(path, prior)?
  if let Err(problem) = fs.fsync(dir / ".") {
    if problem.errno == 22 { return Err(Failure.Unavailable("directory sync"), cause: problem) }
    return Err(problem)
  }
  let generation = random.secure_bytes(16)?
  let temp = dir / f".tmp-{random.secure_bytes(16)?.hex()}"
  fs.mknod(temp, "file", 0o600)?
  let publishing = try {
    stage(temp, generation, source)?
    require_prior(path, prior)?
    if prior == null {
      if let Err(problem) = fs.rename_noreplace(temp, path) {
        if problem.errno == 22 { Err(Failure.Unavailable("no-replace rename"), cause: problem)? }
        Err(problem)?
      }
    } else {
      temp.rename(to: path, overwrite: true)?
    }
    ()
  }
  if let Err(problem) = publishing {
    if let Err(cleanup) = temp.unlink() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  if let Err(problem) = fs.fsync(dir / ".") { return Err(Failure.Uncertain("snapshot directory sync"), cause: problem) }
  Ok(generation.hex())
}

## Load uses one descriptor throughout, including the private RAM and disk copies.
export proc load(dir: Path, name: Str, expected: Str) -> Result[board.Board, Error] {
  let file = reader(target(dir, name)?)?
  let restored = try {
    let saved = read(file)?
    if saved.generation != expected { Err(Failure.Conflict("snapshot generation"))? }
    if !saved.state.machine.interfaces.is_empty() { Err(Failure.Denied("missing TAP grant"))? }
    control.restore(control.Embedded(saved, dir))?
  }
  if let Err(problem) = file.close() {
    if let Ok(machine) = restored { board.destroy(machine)? }
    return Err(problem)
  }
  restored
}
