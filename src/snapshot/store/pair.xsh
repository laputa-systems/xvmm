##! Legacy snapshots have separate state and RAM names. Replacement of a pair is unsupported.

use api.routes
use contracts.errors
use host.files
use lifecycle.board
use snapshot.state.format
use snapshot.store.memory

const PAGE = 4096
const CHUNK = 4096

proc read(path: Path, limit: Int) -> Result[Bytes, Error] {
  let file = files.open(path)?
  let result = try {
    let size = file.size()?
    if size > limit { Err(errors.VmmError.Invalid("snapshot file too large"))? }
    let data = file.read_at(0, size)?
    if data.len() != size { Err(errors.VmmError.Invalid("short snapshot file"))? }
    data
  }
  if let Err(cleanup) = file.close() {
    if let Err(problem) = result { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(cleanup)
  }
  result
}

## Reads at most the state format's 16 MiB budget.
export proc state(path: Path) -> Result[format.State, Error] {
  format.decode(read(path, format.MAX_STATE_BYTES)?)
}

proc merge(bitmap: SharedMap, start: Int, bits: Bytes, length: Int) -> Result[Unit, Error] {
  if bits.len() < length { return Err(errors.VmmError.Host("short KVM dirty log")) }
  var offset = 0
  while offset < length {
    let size = if length - offset < CHUNK { length - offset } else { CHUNK }
    let part = bits[offset..offset + size]
    if part != bytes.zero(size)? {
      let host = bitmap.read_at(start + offset, size)?
      let merged = [bytes.unpack_le(host, 1, offset: i)?.bit_or(bytes.unpack_le(part, 1, offset: i)?) for i in range(size)]
      bitmap.write_at(start + offset, bytes.from_ints(merged)?)?
    }
    offset += size
  }
  Ok(())
}

proc dirty(source: board.Board) -> Result[List[Bytes], Error] {
  if !source.machine.track_dirty_pages { return Ok([]) }
  guard let bitmap = source.ram.dirty else { return Err(errors.VmmError.Host("missing dirty bitmap")) }
  for index in range(source.ram.ranges.len()) {
    let region = source.ram.ranges[index]
    let count = region.length / PAGE
    let start = region.offset / PAGE / 8
    if region.offset % (PAGE * 8) != 0 { return Err(errors.VmmError.Unsupported("unaligned dirty bitmap")) }
    let bits = linux.kvm_dirty_log(source.vm.fd, index, count)?
    if let Err(problem) = merge(bitmap, start, bits, (count + 7) / 8) {
      # GET_DIRTY_LOG clears KVM's copy. Replaying the whole OR is idempotent.
      if let Err(cleanup) = merge(bitmap, start, bits, (count + 7) / 8) {
        return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem)
      }
      return Err(problem)
    }
  }
  let length = (source.ram.size / PAGE + 7) / 8
  var chunks: List[Bytes] = []
  var offset = 0
  while offset < length {
    let size = if length - offset < CHUNK { length - offset } else { CHUNK }
    chunks += [bitmap.read_at(offset, size)?]
    offset += size
  }
  Ok(chunks)
}

proc clear(bitmap: SharedMap, chunks: List[Bytes]) -> Result[Unit, Error] {
  for index in range(chunks.len()) {
    if let Err(problem) = bitmap.write_at(index * CHUNK, bytes.zero(chunks[index].len())?) {
      var cleanup: List[Error] = []
      for prior in range(index + 1) {
        if let Err(failure) = bitmap.write_at(prior * CHUNK, chunks[prior]) { cleanup += [failure] }
      }
      if cleanup.is_empty() { return Err(problem) }
      return Err(errors.VmmError.Host(errors.combined(problem, cleanup)), cause: problem)
    }
  }
  Ok(())
}

type Placeholder = {dev: Int, ino: Int, changed: Int}

proc placeholder(path: Path) -> Result[Placeholder, Error] {
  let entry = fs.stat(path, follow_symlinks: false)?
  let parent = fs.stat(path.parent(), follow_symlinks: true)?
  let uid = applet.current_euid()
  if entry.kind != "file" or entry.size >= format.MAGIC.len() or entry.uid != uid or entry.nlink != 1 or
    entry.mode.bit_and(0o7111) != 0 or entry.mode.bit_and(0o200) == 0 or parent.uid != uid or parent.mode.bit_and(0o022) != 0 {
    return Err(errors.VmmError.Unsupported("state replacement"))
  }
  Ok(Placeholder(dev: entry.dev, ino: entry.ino, changed: entry.ctime_ns))
}

proc rollback(temp: memory.Staged, path: Path) -> Result[Unit, Error] {
  memory.confirm(temp, path)?
  path.unlink()
}

## Existing pairs are refused. The legacy caller owns the directory and any state placeholder.
export proc write(source: board.Board, paths: routes.SnapshotFiles, data: Bytes) -> Result[Unit, Error] {
  if paths.memory.exists(follow_symlinks: false)? { return Err(errors.VmmError.Unsupported("snapshot replacement")) }
  if paths.memory.name_bytes() == paths.state.name_bytes() and paths.memory.parent().resolve()? == paths.state.parent().resolve()? {
    return Err(errors.VmmError.Invalid("identical snapshot paths"))
  }
  let old = if paths.state.exists(follow_symlinks: false)? { placeholder(paths.state)? } else { null }
  let sparse = paths.differential and source.machine.track_dirty_pages
  let chunks = dirty(source)?
  let ram = memory.stage_ram(paths.memory, source.ram, if sparse { chunks } else { null })?
  let state_image = memory.stage_state(paths.state, data)
  if let Err(problem) = state_image {
    if let Err(cleanup) = memory.release(ram) { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  let temp = state_image?
  var moved = false
  var ram_linked = false
  var state_linked = false
  let attempt = try {
    memory.link(ram, paths.memory)?
    ram_linked = true
    memory.confirm(ram, paths.memory)?
    if let previous = old {
      if placeholder(paths.state)? != previous { Err(errors.VmmError.Invalid("changed state placeholder"))? }
      temp.path.rename(to: paths.state, overwrite: true)?
      moved = true
    } else {
      memory.link(temp, paths.state)?
      state_linked = true
      memory.confirm(temp, paths.state)?
    }
    ()
  }
  var failures: List[Error] = []
  if let Err(problem) = attempt {
    failures += [problem]
    if state_linked {
      if let Err(failure) = rollback(temp, paths.state) { failures += [failure] }
    }
    if ram_linked {
      if let Err(failure) = rollback(ram, paths.memory) { failures += [failure] }
    }
  }
  let released = if moved { temp.root.close() } else { memory.release(temp) }
  if let Err(problem) = released { failures += [problem] }
  if let Err(problem) = memory.release(ram) { failures += [problem] }
  if failures.len() == 1 { return Err(failures[0]) }
  if !failures.is_empty() { return Err(errors.VmmError.Host(errors.combined(failures[0], failures[1..])), cause: failures[0]) }
  fs.fsync(paths.memory.parent())?
  if paths.state.parent() != paths.memory.parent() { fs.fsync(paths.state.parent())? }
  if let bitmap = source.ram.dirty { clear(bitmap, chunks)? }
  Ok(())
}
