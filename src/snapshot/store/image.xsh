##! A single descriptor holds the manifest, state, RAM and full drive extents.

use contracts.errors
use contracts.machine
use devices.block.block
use lifecycle.board
use lifecycle.devices
use snapshot.control.models
use snapshot.state.format
use snapshot.store.memory

const HEADER = 112
const MAGIC = b"XVMMSNAP"
const BLOCK_BYTES = 8 + 32 + 48 + 20

## Offsets refer only to the pinned file that passed verification.
export type Image = {file: FsFile, generation: Str, state: format.State, start: Int}

pure invalid() -> Error { errors.VmmError.Invalid("native snapshot image") }

pure raw(digest: Digest) -> Result[Bytes, Error] { digest.base64().base64_decode() }

pure checksum(prefix: Bytes, state: Bytes) -> Result[Bytes, Error] {
  raw(hash.sha256(bytes.concat([prefix, state])))
}

## The state checksum also protects every preceding manifest field.
export pure manifest(generation: Bytes, state: Bytes, size: Int, digest: Digest) -> Result[Bytes, Error] {
  if generation.len() != 16 { return Err(invalid()) }
  let prefix = bytes.concat([MAGIC, bytes.pack_le(1, 4)?, bytes.zero(4)?, generation,
    bytes.pack_le(state.len(), 8)?, bytes.pack_le(size, 8)?, raw(digest)?])
  Ok(bytes.concat([prefix, checksum(prefix, state)?]))
}

pure length(data: Bytes, at: Int, remaining: Int) -> Result[Int, Error] {
  guard let size = bytes.unpack_le(data, 8, offset: at) else { return Err(invalid()) }
  if size < 0 or size > remaining { return Err(invalid()) }
  Ok(size)
}

## Checks every extent before restore allocates RAM or creates private disks.
export proc verify(file: FsFile) -> Result[Image, Error] {
  let size = file.size()?
  if size < HEADER { return Err(invalid()) }
  let header = file.read_at(0, HEADER)?
  if header.len() != HEADER or header[..8] != MAGIC { return Err(invalid()) }
  if bytes.unpack_le(header, 4, offset: 8)? != 1 or bytes.unpack_le(header, 4, offset: 12)? != 0 {
    return Err(errors.VmmError.Unsupported("snapshot manifest version or flags"))
  }
  let count = length(header, 32, size - HEADER)?
  if count > format.MAX_STATE_BYTES { return Err(invalid()) }
  let start = HEADER + count
  let ram = length(header, 40, size - start)?
  let data = file.read_at(HEADER, count)?
  if data.len() != count or checksum(header[..80], data)? != header[80..] { return Err(invalid()) }
  let state = format.decode(data)?
  let digest = header[48..80]
  if state.machine.memory != ram or state.memory_digest != digest.hex() { return Err(invalid()) }
  if memory.digest(file, ram, start)?.hex() != digest.hex() { return Err(invalid()) }
  var offset = start + ram
  for index in range(state.machine.drives.len()) {
    if index + 3 >= state.devices.len() { return Err(invalid()) }
    let record = state.devices[index + 3]
    format.require_record(record, state.machine.drives[index].id, models.BLOCK)?
    if record.state.len() != BLOCK_BYTES { return Err(invalid()) }
    let extent = length(record.state, 0, size - offset)?
    if memory.digest(file, extent, offset)?.hex() != record.state[8..40].hex() { return Err(invalid()) }
    offset += extent
  }
  if offset != size { return Err(invalid()) }
  Ok(Image(file:, generation: header[16..32].hex(), state:, start:))
}

proc copy(source: FsFile, start: Int, size: Int, dest: FsFile, at: Int) -> Result[Unit, Error] {
  var offset = at
  for data in memory.file_chunks(source, size, start) {
    dest.write_at(offset, data)?
    offset += data.len()
  }
  Ok(())
}

## Takes bytes only from the stopped board's authorized descriptors.
export proc write(file: FsFile, generation: Bytes, source: board.Board, state: format.State, digest: Digest) -> Result[Unit, Error] {
  let data = format.encode(state)?
  file.write_at(0, manifest(generation, data, source.ram.size, digest)?)?
  file.write_at(HEADER, data)?
  var offset = HEADER + data.len()
  for chunk in memory.contents(source.ram) {
    file.write_at(offset, chunk)?
    offset += chunk.len()
  }
  for index in range(state.machine.drives.len()) {
    let device = match source.slots[index].model {
      devices.Block(value) => value
      else => { return Err(invalid()) }
    }
    let size = device.file.size()?
    if size > 9223372036854775807 - offset { return Err(invalid()) }
    copy(device.file, 0, size, file, offset)?
    offset += size
  }
  let _ = verify(file)?
  Ok(())
}

## Unlink before copying. The board's descriptor alone retains the private disk.
export proc disk(image: Image, dir: Path, drive: machine.Drive, start: Int, size: Int) -> Result[block.Block, Error] {
  let path = dir / f".tmp-{random.secure_bytes(16)?.hex()}"
  fs.mknod(path, "file", 0o600)?
  let writer = match fs.open_file(path) {
    Ok(value) => value
    Err(problem) => { path.unlink()?; return Err(problem) }
  }
  var reader: FsFile? = null
  var linked = true
  let result = try {
    if drive.read_only {
      let file = fs.open_file(path, writable: false)?
      reader = file
      if file.identity()? != writer.identity()? { Err(errors.VmmError.Host("changed private disk"))? }
    }
    path.unlink()?
    linked = false
    copy(image.file, start, size, writer, 0)?
    block.initialize({...drive, path}, reader ?? writer, block.Anonymous)?
  }
  var failures: List[Error] = []
  if let Err(problem) = result { failures += [problem] }
  if drive.read_only or result is Err(_) {
    if let Err(problem) = writer.close() { failures += [problem] }
  }
  if !failures.is_empty() {
    if let file = reader { if let Err(problem) = file.close() { failures += [problem] } }
    if linked { if let Err(problem) = path.unlink() { failures += [problem] } }
    if failures.len() == 1 { return Err(failures[0]) }
    return Err(errors.VmmError.Host(errors.combined(failures[0], failures[1..])), cause: failures[0])
  }
  result
}
