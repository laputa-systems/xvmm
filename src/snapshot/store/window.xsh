##! Versioned state for a single block MMIO register window.

use contracts.errors
use devices.block.block as device_block
use snapshot.store.block
use virtio.mmio.transport
use virtio.queue.ring

const MAX_U32 = 4294967295
const VERSION_1 = 4294967296
const EVENT_INDEX = 536870912

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"window snapshot: {reason}") }

pure check(device: transport.Transport, saved: block.State) -> Result[Unit, Error] {
  if device.device_type != device_block.TYPE or device.queues.len() != 1 { return Err(invalid("device")) }
  if device.queues[0] != saved.queue or device.accepted != saved.accepted { return Err(invalid("block state")) }
  if device.status < 0 or device.status > 255 { return Err(invalid("status")) }
  let base = device.status.bit_and(63)
  if base not in [0, 1, 3, 11, 15] or (device.status.bit_and(64) != 0 and base != 15) { return Err(invalid("status")) }
  if device.features < 0 or device.features > MAX_U32 { return Err(invalid("offered features")) }
  if saved.accepted < 0 or saved.accepted.bit_and(device.features + VERSION_1) != saved.accepted { return Err(invalid("features")) }
  if base < 3 and saved.accepted != 0 { return Err(invalid("early features")) }
  if base < 11 and saved.queue != ring.Queue(size: ring.MAX_SIZE) { return Err(invalid("early queue")) }
  if base < 15 and (saved.pending != null or saved.queue.next_available != 0 or saved.queue.next_used != 0 or saved.queue.settled != 0) {
    return Err(invalid("early activity"))
  }
  let event = saved.accepted.bit_and(EVENT_INDEX) != 0
  if saved.queue.event_index != (base == 15 and event) { return Err(invalid("event index")) }
  for value in [device.offered_page, device.accepted_page, device.selected, device.generation] {
    if value < 0 or value > MAX_U32 { return Err(invalid("register")) }
  }
  if device.interrupt < 0 or device.interrupt > 3 { return Err(invalid("interrupt")) }
  Ok(())
}

## Encode transport registers with queue and features supplied by the block suffix.
export pure encode(device: transport.Transport, saved: block.State) -> Result[Bytes, Error] {
  let _ = check(device, saved)?
  Ok(bytes.concat([
    b"\x01", bytes.pack_le(device.status, 1)?, bytes.pack_le(device.interrupt, 1)?,
    bytes.pack_le(device.offered_page, 4)?, bytes.pack_le(device.accepted_page, 4)?,
    bytes.pack_le(device.selected, 4)?, bytes.pack_le(device.generation, 4)?,
  ]))
}

## Restore transport registers using a validated block suffix and device configuration.
export pure decode(data: Bytes, saved: block.State, device_type: Int, features: Int) -> Result[transport.Transport, Error] {
  if data.len() != 19 { return Err(invalid("length")) }
  if bytes.unpack_le(data, 1)? != 1 { return Err(errors.VmmError.Unsupported("window snapshot version")) }
  let device = transport.Transport(
    device_type:, features:, queues: [saved.queue], accepted: saved.accepted,
    status: bytes.unpack_le(data, 1, offset: 1)?, interrupt: bytes.unpack_le(data, 1, offset: 2)?,
    offered_page: bytes.unpack_le(data, 4, offset: 3)?, accepted_page: bytes.unpack_le(data, 4, offset: 7)?,
    selected: bytes.unpack_le(data, 4, offset: 11)?, generation: bytes.unpack_le(data, 4, offset: 15)?,
  )
  let _ = check(device, saved)?
  Ok(device)
}
