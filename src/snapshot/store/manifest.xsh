##! Snapshot v1 framing and image integrity, independent of publication and host compatibility.

use contracts.errors
use contracts.layout
use contracts.machine
use memory.guest
use snapshot.state.format
use snapshot.store.block

## Bytes to read before allocating space for state.
export const SIZE = 112

## Independent supervisor limits in bytes, including a cap on the whole file.
export type Limits = {state: Int, memory: Int, total: Int}

## Unverified lengths from a fixed header.
export type Sizes = {state: Int, memory: Int}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"snapshot: {reason}") }

pure digest(data: Bytes) -> Result[Bytes] { hash.sha256(data).base64().base64_decode() }

## Build the fixed header from encoded state and the measured full RAM image.
export pure encode(generation: Bytes, state: Bytes, memory_size: Int, memory_digest: Bytes) -> Result[Bytes, Error] {
  if generation.len() != 16 or memory_digest.len() != 32 or state.is_empty() or memory_size <= 0 {
    return Err(invalid("header fields"))
  }
  let prefix = bytes.concat([
    b"XVMMSNAP", bytes.pack_le(1, 4)?, bytes.zero(4)?, generation,
    bytes.pack_le(state.len(), 8)?, bytes.pack_le(memory_size, 8)?, memory_digest,
  ])
  Ok(bytes.concat([prefix, digest(bytes.concat([prefix, state]))?]))
}

## Check the fixed header before reading state. Remaining space may contain drive images.
export pure inspect(header: Bytes, extent: Int, limits: Limits) -> Result[Sizes, Error] {
  if header.len() != SIZE or extent < SIZE or extent > limits.total { return Err(invalid("extent")) }
  return Err(invalid("magic")) when header[..8] != b"XVMMSNAP"
  if header[8..12] != bytes.pack_le(1, 4)? or header[12..16] != bytes.zero(4)? {
    return Err(errors.VmmError.Unsupported("snapshot version or flags"))
  }
  let state = bytes.unpack_signed(header, 32, 8, "little")?
  let memory = bytes.unpack_signed(header, 40, 8, "little")?
  if state <= 0 or state > limits.state or state > extent - SIZE { return Err(invalid("state length")) }
  if memory <= 0 or memory > limits.memory or memory > extent - SIZE - state { return Err(invalid("memory length")) }
  Ok(Sizes(state:, memory:))
}

## Check integrity and block queues of a bounded image. Restore requires separate
## checks of transport state, resource grants and host compatibility.
export pure verify(image: Bytes, limits: Limits) -> Result[format.State, Error] {
  return Err(invalid("short header")) when image.len() < SIZE
  let header = image[..SIZE]
  let sizes = inspect(header, image.len(), limits)?
  let ram_at = SIZE + sizes.state
  let encoded = image[SIZE..ram_at]
  if digest(bytes.concat([header[..80], encoded]))? != header[80..] { return Err(invalid("state digest")) }
  let saved = format.decode(encoded)?
  let config = saved.machine
  if config.vcpus < 1 or config.vcpus > machine.MAX_VCPUS { return Err(invalid("processor count")) }
  let _ = format.require_layout(saved)?
  if config.memory != sizes.memory or sizes.memory % machine.MEBIBYTE != 0 { return Err(invalid("memory layout")) }
  var cursor = ram_at + sizes.memory
  let expected = header[48..80].hex()
  if saved.memory_digest != expected or hash.sha256(image[ram_at..cursor]).hex() != expected {
    return Err(invalid("memory digest"))
  }
  if config.vsock != null or !config.interfaces.is_empty() { return Err(errors.VmmError.Unsupported("snapshot devices")) }
  if saved.devices.len() != config.drives.len() or config.drives.len() > layout.LAST_DEVICE_LINE - layout.FIRST_DEVICE_LINE + 1 {
    return Err(invalid("drive count"))
  }
  var seen = []
  var positions = []
  let ram = guest.ranges(sizes.memory)
  for index in range(config.drives.len()) {
    let record = saved.devices[index]
    if record.kind != "block-v1" { return Err(errors.VmmError.Unsupported("snapshot device encoding")) }
    if record.id.is_empty() or record.id != config.drives[index].id or record.id in seen { return Err(invalid("drive id")) }
    seen += [record.id]
    return Err(invalid("block record")) when record.state.len() <= 40
    let bounds = block.Bounds(ram:, drive: config.drives[index], slots: config.drives.len())
    let model = block.decode(record.state[40..], bounds)?
    if let position = model.pending { positions += [position] }
    let length = bytes.unpack_signed(record.state, 0, 8, "little")?
    return Err(invalid("drive length")) when length < 0 or length > image.len() - cursor
    if hash.sha256(image[cursor..cursor + length]).hex() != record.state[8..40].hex() { return Err(invalid("drive digest")) }
    cursor += length
  }
  for index in range(positions.len()) {
    return Err(invalid("pending queue order")) when index not in positions
  }
  return Err(invalid("trailing data")) when cursor != image.len()
  Ok(saved)
}
