##! Guest RAM on disk: full and differential files, and private restores.

use contracts.errors
use host.files
use memory.guest

const PAGE = 4096
const CHUNK = 1048576

enum Image { State(Bytes), Ram(guest.Memory, List[Int]?) }

proc stage(path: Path, image: Image) -> Result[Path, Error] {
  let temp = fs.temp_sibling(path)?
  fs.mknod(temp, "file", 384)?
  let opened = fs.open_file(temp)
  if let Err(problem) = opened {
    if let Err(cleanup) = temp.remove() { return Err(errors.VmmError.Host(errors.combined(problem, [cleanup])), cause: problem) }
    return Err(problem)
  }
  let file = opened?
  let written = try {
    match image {
      State(data) => file.write_at(0, data)?
      Ram(ram, pages) => write_image(file, ram, pages)?
    }
    file.sync()?
  }
  var failures: List[Error] = []
  if let Err(problem) = written { failures += [problem] }
  if let Err(problem) = file.close() { failures += [problem] }
  if !failures.is_empty() {
    if let Err(problem) = temp.remove() { failures += [problem] }
    if failures.len() == 1 { return Err(failures[0]) }
    return Err(errors.VmmError.Host(errors.combined(failures[0], failures[1..])), cause: failures[0])
  }
  Ok(temp)
}

## Stages a synced state image beside its destination.
export proc stage_state(path: Path, data: Bytes) -> Result[Path, Error] {
  stage(path, State(data))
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
  let published = temp.rename(to: path)
  if let Err(problem) = published {
    if let Err(failure) = temp.remove() { return Err(errors.VmmError.Host(errors.combined(problem, [failure])), cause: problem) }
    return Err(problem)
  }
  Ok(())
}

## Writes RAM to a new file that appears complete or not at all.
export proc write_full(ram: guest.Memory, path: Path) -> Result[Unit, Error] {
  publish(path, Ram(ram, null))
}

## Writes the pages with the given numbers into a new sparse file.
export proc write_differential(ram: guest.Memory, path: Path, pages: List[Int]) -> Result[Unit, Error] {
  publish(path, Ram(ram, pages))
}

stream chunks(file: FsFile, size: Int) -> Stream[Bytes] {
  var offset = 0
  while offset < size {
    let length = if size - offset < CHUNK { size - offset } else { CHUNK }
    let data = file.read_at(offset, length)?
    if data.len() != length { Err(errors.VmmError.Invalid("short snapshot input"))? }
    yield data
    offset += length
  }
}

## Hashes the specified extent of the opened image.
export proc digest(file: FsFile, size: Int) -> Result[Digest, Error] {
  hash.digest_stream(chunks(file, size), "sha256")
}

stream contents(ram: guest.Memory) -> Stream[Bytes] {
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

proc copy_into(file: FsFile, ram: guest.Memory) -> Result[Unit, Error] {
  var offset = 0
  for data in chunks(file, ram.size) {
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

proc private_copy(dir: Path, file: FsFile, size: Int) -> Result[guest.Memory, Error] {
  if file.size()? != size { return Err(errors.VmmError.Invalid("snapshot memory size")) }
  let ram = guest.allocate(dir, size)?
  if let Err(problem) = copy_into(file, ram) {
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
