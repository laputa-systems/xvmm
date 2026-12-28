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

proc dirty(source: board.Board) -> Result[List[Int], Error] {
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
  guest.take_dirty(source.ram)
}

## A state placeholder shorter than the magic cannot already identify a snapshot.
export proc write(source: board.Board, paths: routes.SnapshotFiles, data: Bytes) -> Result[Unit, Error] {
  if paths.memory.exists(follow_symlinks: false)? { return Err(errors.VmmError.Unsupported("snapshot replacement")) }
  let placeholder = paths.state.exists(follow_symlinks: false)?
  if placeholder {
    let _ = read(paths.state, format.MAGIC.len() - 1)?
  }
  let temp = memory.stage_state(paths.state, data)?
  var pages: List[Int] = []
  var published = false
  let attempt = try {
    pages = dirty(source)?
    if paths.differential and source.machine.track_dirty_pages {
      memory.write_differential(source.ram, paths.memory, pages)?
    } else {
      memory.write_full(source.ram, paths.memory)?
    }
    published = true
    temp.rename(to: paths.state, overwrite: placeholder)?
  }
  if let Err(problem) = attempt {
    var cleanup: List[Error] = []
    if published {
      if let Err(failure) = paths.memory.remove() { cleanup += [failure] }
    }
    if let Err(failure) = temp.remove() { cleanup += [failure] }
    for page in pages {
      if let Err(failure) = guest.mark(source.ram, page * PAGE, PAGE) { cleanup += [failure] }
    }
    if cleanup.is_empty() { return Err(problem) }
    return Err(errors.VmmError.Host(errors.combined(problem, cleanup)), cause: problem)
  }
  Ok(())
}
