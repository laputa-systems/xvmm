##! Guest RAM on disk: full and differential files, and private restores.

use contracts.errors
use host.files
use memory.guest

const PAGE = 4096
const CHUNK = 1048576

enum Image { State(Bytes), Ram(guest.Memory, List[Int]?), Sparse(guest.Memory, List[Bytes]) }

## An exclusively created image inside a private directory on the destination filesystem.
export type Staged = {root: FsRoot, path: Path, dev: Int, ino: Int}

proc finish(failures: List[Error]) -> Result[Unit, Error] {
  if failures.is_empty() { return Ok(()) }
  if failures.len() == 1 { return Err(failures[0]) }
  Err(errors.VmmError.Host(errors.combined(failures[0], failures[1..])), cause: failures[0])
}

proc create(root: FsRoot) -> Result[FsFile, Error] {
  let path = root.host_path()? / "image"
  fs.mknod(path, "file", 384)?
  match fs.open_file(path) {
    Ok(file) => Ok(file)
    Err(problem) => {
      if let Err(cleanup) = path.unlink() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
      Err(problem)
    }
  }
}

proc stage(path: Path, image: Image) -> Result[Staged, Error] {
  let root = fs.tempdir_in(path.parent())?
  let opened = create(root)
  if let Err(problem) = opened {
    if let Err(cleanup) = root.close() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  let file = opened?
  let written = try {
    let identity = file.identity()?
    match image {
      State(data) => file.write_at(0, data)?
      Ram(ram, pages) => write_image(file, ram, pages)?
      Sparse(ram, chunks) => {
        file.resize(ram.size)?
        for page in marked(chunks) {
          let offset = page * PAGE
          file.write_at(offset, ram.map.read_at(offset, PAGE)?)?
        }
      }
    }
    file.sync()?
    Staged(root:, path: root.host_path()? / "image", dev: identity.dev, ino: identity.ino)
  }
  var failures: List[Error] = []
  if let Err(problem) = written { failures += [problem] }
  if let Err(problem) = file.close() { failures += [problem] }
  if !failures.is_empty() {
    if let Err(problem) = root.close() { failures += [problem] }
    finish(failures)?
  }
  written
}

stream marked(chunks: List[Bytes]) -> Stream[Int] {
  var base = 0
  for chunk in chunks {
    for at in range(chunk.len()) {
      let value = bytes.unpack_le(chunk, 1, offset: at)?
      if value == 0 { continue }
      var mask = 1
      for bit in range(8) {
        if value.bit_and(mask) != 0 { yield base + at * 8 + bit }
        mask *= 2
      }
    }
    base += chunk.len() * 8
  }
}

## Stages RAM without expanding a dense dirty bitmap into a list of page numbers.
export proc stage_ram(path: Path, ram: guest.Memory, dirty: List[Bytes]?) -> Result[Staged, Error] {
  if let chunks = dirty {
    let empty = bytes.zero(PAGE)?
    for page in marked(chunks) {
      if ram.map.read_at(page * PAGE, PAGE)? == empty { return Err(errors.VmmError.Invalid("zero differential page")) }
    }
    return stage(path, Sparse(ram, chunks))
  }
  stage(path, Ram(ram, null))
}

## Stages a synced state image beside its destination.
export proc stage_state(path: Path, data: Bytes) -> Result[Staged, Error] {
  stage(path, State(data))
}

## Only the private staging name is removed, never a published destination.
export proc release(temp: Staged) -> Result[Unit, Error] {
  var failures: List[Error] = []
  if let Err(problem) = temp.path.unlink() { failures += [problem] }
  if let Err(problem) = temp.root.close() { failures += [problem] }
  finish(failures)
}

## The private name pins the inode until both publications or rollback finish.
export proc confirm(temp: Staged, path: Path) -> Result[Unit, Error] {
  let source = fs.stat(temp.path, follow_symlinks: false)?
  let dest = fs.stat(path, follow_symlinks: false)?
  if source.dev != temp.dev or source.ino != temp.ino or dest.dev != source.dev or dest.ino != source.ino {
    return Err(errors.VmmError.Host("snapshot publication ownership changed"))
  }
  Ok(())
}

## link(2) refuses a competing publisher atomically.
export proc link(temp: Staged, path: Path) -> Result[Unit, Error] {
  let current = fs.stat(temp.path)?
  if current.dev != temp.dev or current.ino != temp.ino { return Err(errors.VmmError.Host("changed staging file")) }
  fs.link(temp.path, path)
}

proc write_image(file: FsFile, ram: guest.Memory, pages: List[Int]?) -> Result[Unit, Error] {
  file.resize(ram.size)?
  if let selected = pages {
    for page in selected {
      if page < 0 or page >= (ram.size + PAGE - 1) / PAGE { Err(errors.VmmError.Invalid("snapshot page outside memory"))? }
      let offset = page * PAGE
      let length = if ram.size - offset < PAGE { ram.size - offset } else { PAGE }
      file.write_at(offset, ram.map.read_at(offset, length)?)?
    }
  } else {
    var offset = 0
    for data in contents(ram) {
      file.write_at(offset, data)?
      offset += data.len()
    }
  }
  Ok(())
}

proc publish(path: Path, image: Image) -> Result[Unit, Error] {
  let temp = stage(path, image)?
  var failures: List[Error] = []
  if let Err(problem) = link(temp, path) { failures += [problem] }
  if let Err(problem) = release(temp) { failures += [problem] }
  finish(failures)
}

## Writes RAM to a new file that appears complete or not at all.
export proc write_full(ram: guest.Memory, path: Path) -> Result[Unit, Error] {
  publish(path, Ram(ram, null))
}

## Writes the pages with the given numbers into a new sparse file.
export proc write_differential(ram: guest.Memory, path: Path, pages: List[Int]) -> Result[Unit, Error] {
  publish(path, Ram(ram, pages))
}

## Bounded positioned reads from one extent of a pinned file.
export stream file_chunks(file: FsFile, size: Int, start = 0) -> Stream[Bytes] {
  var offset = 0
  while offset < size {
    let length = if size - offset < CHUNK { size - offset } else { CHUNK }
    let data = file.read_at(start + offset, length)?
    if data.len() != length { Err(errors.VmmError.Invalid("short snapshot input"))? }
    yield data
    offset += length
  }
}

## Hashes the specified extent of the opened image.
export proc digest(file: FsFile, size: Int, start = 0) -> Result[Digest, Error] {
  hash.digest_stream(file_chunks(file, size, start), "sha256")
}

## Full backing in ascending file offset order.
export stream contents(ram: guest.Memory) -> Stream[Bytes] {
  var offset = 0
  while offset < ram.size {
    let length = if ram.size - offset < CHUNK { ram.size - offset } else { CHUNK }
    yield ram.map.read_at(offset, length)?
    offset += length
  }
}

## The digest covers the whole backing, even for a differential save.
export proc fingerprint(ram: guest.Memory) -> Result[Str, Error] {
  Ok(hash.digest_stream(contents(ram), "sha256")?.hex())
}

proc copy_into(file: FsFile, ram: guest.Memory, start: Int) -> Result[Unit, Error] {
  var offset = 0
  for data in file_chunks(file, ram.size, start) {
    ram.map.write_at(offset, data)?
    offset += data.len()
  }
  Ok(())
}

## Refuses an incorrect image before allocating RAM. The caller also checks the private copy.
export proc verify(path: Path, size: Int, expected: Str) -> Result[Unit, Error] {
  let file = files.open(path)?
  let checked = try {
    if file.size()? != size { Err(errors.VmmError.Invalid("snapshot memory size"))? }
    if digest(file, size)?.hex() != expected { Err(errors.VmmError.Invalid("snapshot memory digest"))? }
    ()
  }
  if let Err(cleanup) = file.close() {
    if let Err(problem) = checked { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(cleanup)
  }
  checked
}

proc mapping(dir: Path, length: Int) -> Result[SharedMap, Error] {
  let root = fs.tempdir_in(dir)?
  var failures: List[Error] = []
  let mapped = try {
    let file = create(root)?
    let attempt = try {
      (root.host_path()? / "image").unlink()?
      file.resize(length)?
      fs.map_shared(file, length)?
    }
    if let Err(problem) = file.close() { failures += [problem] }
    attempt?
  }
  if let Err(problem) = root.close() { failures += [problem] }
  if let Err(problem) = mapped { failures = [problem, @failures] }
  if !failures.is_empty() {
    if let Ok(held) = mapped {
      if let Err(problem) = held.close() { failures += [problem] }
    }
    finish(failures)?
  }
  mapped
}

## Copies a checked extent into anonymous writable RAM with a fresh dirty map.
export proc private_copy(dir: Path, file: FsFile, size: Int, start = 0) -> Result[guest.Memory, Error] {
  let extent = file.size()?
  if size <= 0 or start < 0 or start > extent or size > extent - start or (start == 0 and size != extent) {
    return Err(errors.VmmError.Invalid("snapshot memory size"))
  }
  let backing = mapping(dir, size)?
  let length = ((size - 1) / (PAGE * 8 * PAGE) + 1) * PAGE
  let dirty = match mapping(dir, length) {
    Ok(bits) => bits
    Err(problem) => {
      if let Err(cleanup) = backing.close() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
      return Err(problem)
    }
  }
  let ram = guest.Memory(map: backing, size:, ranges: guest.ranges(size), dirty:)
  if let Err(problem) = copy_into(file, ram, start) {
    if let Err(cleanup) = guest.release(ram) { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  Ok(ram)
}

## RAM holding a private copy of a file: guest writes never reach the file.
export proc restore(dir: Path, path: Path, size: Int) -> Result[guest.Memory, Error] {
  if size <= 0 { return Err(errors.VmmError.Invalid("invalid memory size")) }
  let file = files.open(path)?
  let copied = private_copy(dir, file, size)
  let closed = file.close()
  if let Err(problem) = copied {
    if let Err(cleanup) = closed { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  let ram = copied?
  if let Err(problem) = closed {
    if let Err(cleanup) = guest.release(ram) { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  Ok(ram)
}
