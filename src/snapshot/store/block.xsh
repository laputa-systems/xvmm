##! Fixed-width block-v1 suffix after the drive image length and digest.

use contracts.errors
use contracts.machine
use memory.guest
use virtio.queue.ring

const VERSION = 1
const VIRTIO_VERSION_1 = 4294967296
const BLOCK_V1_FEATURES = 536876096
const EVENT_INDEX = 536870912
const IDLE = 65535

## pending is the zero-based position in the board's ordered retry list.
export type State = {queue: ring.Queue, accepted: Int, pending: Int?}

## The machine supplies drive policy. slots counts all queues on the board.
export type Bounds = {ram: List[guest.Range], drive: machine.Drive, slots: Int}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"block snapshot: {reason}") }

pure check(saved: State, bounds: Bounds) -> Result[Unit, Error] {
  let q = saved.queue
  let offered = BLOCK_V1_FEATURES + VIRTIO_VERSION_1 + (if bounds.drive.read_only { 32 } else { 0 }) + (if bounds.drive.writeback { 512 } else { 0 })
  if saved.accepted < 0 or saved.accepted.bit_and(offered) != saved.accepted {
    return Err(invalid("features"))
  }
  let negotiated = saved.accepted.bit_and(EVENT_INDEX) != 0
  if q.event_index != negotiated and (q.event_index or saved.pending != null) { return Err(invalid("event index")) }
  for value in [q.size, q.next_available, q.next_used, q.settled] {
    return Err(invalid("queue field")) when value < 0 or value > 65535
  }
  if q.ready {
    return Err(invalid("queue layout")) when ring.validate(q, bounds.ram) is Err(_)
    if q.next_available != q.next_used or q.next_used != q.settled { return Err(invalid("unfinished request")) }
  }
  if let position = saved.pending {
    if !q.ready or position < 0 or position >= bounds.slots or position >= IDLE {
      return Err(invalid("pending position"))
    }
  }
  Ok(())
}

## Encode only quiescent queue values. The machine record owns drive policy.
export pure encode(saved: State, bounds: Bounds) -> Result[Bytes, Error] {
  let _ = check(saved, bounds)?
  let q = saved.queue
  let flags = (if q.ready { 1 } else { 0 }) + (if q.event_index { 2 } else { 0 })
  Ok(bytes.concat([
    bytes.pack_le(VERSION, 1)?, bytes.pack_le(flags, 1)?, bytes.pack_le(saved.pending ?? IDLE, 2)?,
    bytes.pack_le(saved.accepted, 8)?, bytes.pack_le(q.size, 2)?, bytes.pack_le(q.next_available, 2)?,
    bytes.pack_le(q.next_used, 2)?, bytes.pack_le(q.settled, 2)?, bytes.pack_signed(q.descriptors, 8, "little")?,
    bytes.pack_signed(q.driver, 8, "little")?, bytes.pack_signed(q.device, 8, "little")?,
  ]))
}

## Restore queue values only. Transport activation and global retry order need board validation.
export pure decode(data: Bytes, bounds: Bounds) -> Result[State, Error] {
  guard data.len() == 44 else { return Err(invalid("length")) }
  if bytes.unpack_le(data, 1)? != VERSION { return Err(errors.VmmError.Unsupported("block snapshot version")) }
  let flags = bytes.unpack_le(data, 1, offset: 1)?
  return Err(invalid("flags")) when flags > 3
  let position = bytes.unpack_le(data, 2, offset: 2)?
  let queue = ring.Queue(
    ready: flags.bit_and(1) != 0, event_index: flags.bit_and(2) != 0,
    size: bytes.unpack_le(data, 2, offset: 12)?, next_available: bytes.unpack_le(data, 2, offset: 14)?,
    next_used: bytes.unpack_le(data, 2, offset: 16)?, settled: bytes.unpack_le(data, 2, offset: 18)?,
    descriptors: bytes.unpack_signed(data, 20, 8, "little")?, driver: bytes.unpack_signed(data, 28, 8, "little")?,
    device: bytes.unpack_signed(data, 36, 8, "little")?,
  )
  let saved = State(queue:, accepted: bytes.unpack_signed(data, 4, 8, "little")?, pending: if position == IDLE { null } else { position })
  let _ = check(saved, bounds)?
  Ok(saved)
}
