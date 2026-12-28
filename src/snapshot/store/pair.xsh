##! Legacy snapshots have separate state and RAM names. Replacement of a pair is unsupported.

use api.routes
use contracts.errors
use host.files
use lifecycle.board
use memory.guest
use snapshot.state.format
use snapshot.store.memory

const PAGE = 4096
const BIT = [1, 2, 4, 8, 16, 32, 64, 128]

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
  format.decode(read(path, 16777216)?)
}

proc dirty(source: board.Board, sparse: Bool) -> Result[List[Int], Error] {
  if !source.machine.track_dirty_pages { return Ok([]) }
  for index in range(source.ram.ranges.len()) {
    let region = source.ram.ranges[index]
    let count = region.length / PAGE
    let bits = linux.kvm_dirty_log(source.vm.fd, index, count)?
    for at in range((count + 7) / 8) {
      guard let value = bits.byte_at(at) else { return Err(errors.VmmError.Host("short dirty log")) }
      if value == 0 { continue }
      for bit in range(8) {
        let page = at * 8 + bit
        if page < count and value.bit_and(BIT[bit]) != 0 {
          guest.mark(source.ram, region.offset + page * PAGE, PAGE)?
        }
      }
    }
  }
  if !sparse { return Ok([]) }
  guard let bitmap = source.ram.dirty else { return Err(errors.VmmError.Host("missing dirty bitmap")) }
  let bits = bitmap.read_at(0, (source.ram.size / PAGE + 7) / 8)?
  var pages: List[Int] = []
  for at in range(bits.len()) {
    let value = bytes.unpack_le(bits, 1, offset: at)?
    if value == 0 { continue }
    for bit in range(8) {
      if value.bit_and(BIT[bit]) != 0 { pages += [at * 8 + bit] }
    }
  }
  Ok(pages)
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

## Existing pairs are refused. The legacy caller owns the directory and any state placeholder.
export proc write(source: board.Board, paths: routes.SnapshotFiles, data: Bytes) -> Result[Unit, Error] {
  if paths.memory.exists(follow_symlinks: false)? { return Err(errors.VmmError.Unsupported("snapshot replacement")) }
  if paths.memory.name_bytes() == paths.state.name_bytes() and paths.memory.parent().resolve()? == paths.state.parent().resolve()? {
    return Err(errors.VmmError.Invalid("identical snapshot paths"))
  }
  let old = if paths.state.exists(follow_symlinks: false)? { placeholder(paths.state)? } else { null }
  let sparse = paths.differential and source.machine.track_dirty_pages
  let pages = dirty(source, sparse)?
  if sparse {
    let empty = bytes.zero(PAGE)?
    for page in pages {
      if source.ram.map.read_at(page * PAGE, PAGE)? == empty { return Err(errors.VmmError.Invalid("zero differential page")) }
    }
  }
  let temp = memory.stage_state(paths.state, data)?
  var moved = false
  let attempt = try {
    if sparse { memory.write_differential(source.ram, paths.memory, pages)? } else { memory.write_full(source.ram, paths.memory)? }
    if let previous = old {
      if placeholder(paths.state)? != previous { Err(errors.VmmError.Invalid("changed state placeholder"))? }
      temp.path.rename(to: paths.state, overwrite: true)?
      moved = true
    } else {
      memory.link(temp, paths.state)?
    }
    if source.machine.track_dirty_pages { let _ = guest.take_dirty(source.ram)? }
    ()
  }
  let released = if moved { temp.root.close() } else { memory.release(temp) }
  if let Err(cleanup) = released {
    if let Err(problem) = attempt { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(cleanup)
  }
  attempt
}
