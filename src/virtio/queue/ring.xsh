##! A split virtqueue in guest RAM. The guest writes everything here, also while
##! the device reads it: read each field once, check it, then use the copy.

use contracts.errors
use memory.guest

## The largest queue any device offers.
export const MAX_SIZE = 256

const MAX_ADDRESS = 9223372036854775807

## The driver's settings and how far the device got. The addresses are
## guest-physical. next_available, next_used and settled count requests modulo
## 65536, as the rings do. event_index says that the driver accepted
## VIRTIO_F_EVENT_IDX, and settled is next_used at the last settle.
export type Queue = {
  size: Int = 0,
  ready: Bool = false,
  descriptors: Int = 0,
  driver: Int = 0,
  device: Int = 0,
  next_available: Int = 0,
  next_used: Int = 0,
  event_index: Bool = false,
  settled: Int = 0,
}

## One descriptor. writable means the device writes the buffer. An address of
## 2^63 or more is negative.
export type Buffer = {address: Int, length: Int, writable: Bool}

## A bounded descriptor walk. If terminated is false, NEXT was still set at
## the traversal limit. Complete the request with zero bytes without doing I/O.
export type Chain = {head: Int, buffers: List[Buffer], terminated: Bool}

## A finished request: its chain and the bytes the device wrote.
export type Completed = {chain: Chain, written: Int}

## The next request, or null when the driver has published no more.
export type Taken = {queue: Queue, chain: Chain?}

type Placement = {at: Int, from: Int, length: Int}

pure fault(why: Str) -> Error { errors.VmmError.Guest(f"virtqueue: {why}") }

pure power_of_two(size: Int) -> Bool {
  if size <= 0 or size > MAX_SIZE { return false }
  size.bit_and(size - 1) == 0
}

pure wrapped(value: Int) -> Int { ((value % 65536) + 65536) % 65536 }

pure shifted(base: Int, delta: Int) -> Result[Int, Error] {
  if base < 0 or delta < 0 or base > MAX_ADDRESS - delta { return Err(fault("address out of range")) }
  Ok(base + delta)
}

## Refuses a queue whose size, alignment or location the specification forbids
## with Guest.
export pure validate(queue: Queue, ram: List[guest.Range]) -> Result[Unit, Error] {
  return Err(fault("queue size")) unless power_of_two(queue.size)
  if queue.descriptors < 0 or queue.descriptors % 16 != 0 { return Err(fault("descriptor alignment")) }
  if queue.driver < 0 or queue.driver % 2 != 0 { return Err(fault("available alignment")) }
  if queue.device < 0 or queue.device % 4 != 0 { return Err(fault("used alignment")) }
  let _ = guest.locate(ram, queue.descriptors, queue.size * 16)?
  let _ = guest.locate(ram, queue.driver, 6 + queue.size * 2)?
  let _ = guest.locate(ram, queue.device, 6 + queue.size * 8)?
  Ok(())
}

## Takes the next available request. A chain that never ends stops after size
## buffers. An index outside the table, or more requests than the queue holds,
## fails with Guest and the request stays available. With event indexes, an empty
## queue asks the driver to notify the next request and then looks again, because
## the driver may have published one before it could see that. Buffers are not
## checked against RAM here.
export proc take(queue: Queue, ram: guest.Memory) -> Result[Taken, Error] {
  return Err(fault("queue size")) unless power_of_two(queue.size)
  let next = wrapped(queue.next_available)
  var avail = bytes.unpack_le(guest.read(ram, shifted(queue.driver, 2)?, 2)?, 2)?
  var pending = (avail - next + 65536) % 65536
  if pending > queue.size { return Err(fault("more requests than the queue holds")) }
  if pending == 0 and queue.event_index {
    let event = bytes.pack_le(next, 2)?
    guest.write(ram, shifted(queue.device, 4 + 8 * queue.size)?, event)?
    ram.map.fence(.SeqCst)?
    avail = bytes.unpack_le(guest.read(ram, shifted(queue.driver, 2)?, 2)?, 2)?
    pending = (avail - next + 65536) % 65536
    if pending > queue.size { return Err(fault("more requests than the queue holds")) }
  }
  if pending == 0 {
    return Ok(Taken(queue: {...queue, next_available: next}, chain: null))
  }
  ram.map.fence(.Acquire)?
  let slot = next % queue.size
  let head = bytes.unpack_le(guest.read(ram, shifted(queue.driver, 4 + 2 * slot)?, 2)?, 2)?
  if head >= queue.size { return Err(fault("available head outside the table")) }
  var buffers: List[Buffer] = []
  var index = head
  var walking = true
  var steps = 0
  while walking and steps < queue.size {
    if index < 0 or index >= queue.size { return Err(fault("descriptor index outside the table")) }
    let raw = guest.read(ram, shifted(queue.descriptors, 16 * index)?, 16)?
    let address = bytes.unpack_signed(raw, 0, 8, "little")?
    let length = bytes.unpack_le(raw, 4, offset: 8)?
    let flags = bytes.unpack_le(raw, 2, offset: 12)?
    let following = bytes.unpack_le(raw, 2, offset: 14)?
    buffers += [Buffer(address:, length:, writable: flags.bit_and(2) != 0)]
    steps += 1
    if flags.bit_and(1) == 0 {
      walking = false
    } else {
      if following >= queue.size { return Err(fault("next descriptor outside the table")) }
      index = following
    }
  }
  Ok(Taken(queue: {...queue, next_available: (next + 1) % 65536}, chain: Chain(head:, buffers:, terminated: !walking)))
}

## Publishes a batch of finished requests together: every used entry first,
## then one Release fence and one write of the index. A batch with more entries
## than the queue holds, or a head, length or entry address the used ring cannot
## hold, fails with Guest before any entry is written. The pinned runtime has no
## 16-bit atomic store, so the two-byte index is written by a checked SharedMap
## copy at its two-byte aligned address after the fence; see Known limits in
## docs/roadmap.md.
export proc finish_all(queue: Queue, ram: guest.Memory, completed: List[Completed]) -> Result[Queue, Error] {
  return Err(fault("queue size")) unless power_of_two(queue.size)
  if completed.len() > queue.size { return Err(fault("too many completions")) }
  let used = wrapped(queue.next_used)
  let index = shifted(queue.device, 2)?
  let _ = guest.locate(ram.ranges, index, 2)?
  var offset = 0
  for item in completed {
    if item.chain.head < 0 or item.chain.head >= queue.size { return Err(fault("used head outside the table")) }
    if item.written < 0 or item.written > 4294967295 { return Err(fault("written length")) }
    let slot = shifted(queue.device, 4 + 8 * ((used + offset) % queue.size))?
    let _ = guest.locate(ram.ranges, slot, 8)?
    offset += 1
  }
  offset = 0
  for item in completed {
    let slot = shifted(queue.device, 4 + 8 * ((used + offset) % queue.size))?
    guest.write(ram, slot, bytes.concat([bytes.pack_le(item.chain.head, 4)?, bytes.pack_le(item.written, 4)?]))?
    offset += 1
  }
  if offset > 0 {
    ram.map.fence(.Release)?
    guest.write(ram, index, bytes.pack_le((used + offset) % 65536, 2)?)?
  }
  Ok({...queue, next_used: (used + offset) % 65536})
}

## Publishes a finished request: the entry first, then the index. written is the
## number of bytes the device wrote.
export proc finish(queue: Queue, ram: guest.Memory, chain: Chain, written: Int) -> Result[Queue, Error] {
  finish_all(queue, ram, [Completed(chain:, written:)])
}

## A queue after a batch, and whether the driver wants an interrupt for it.
export type Settled = {queue: Queue, interrupt: Bool}

## Ends a batch of finished requests. With event indexes the driver names the
## entry it wants to hear of; without them any finished request interrupts,
## unless the available ring's flags say no.
export proc settle(queue: Queue, ram: guest.Memory) -> Result[Settled, Error] {
  return Err(fault("queue size")) unless power_of_two(queue.size)
  let used = wrapped(queue.next_used)
  let settled = wrapped(queue.settled)
  var interrupt = false
  if used != settled {
    ram.map.fence(.SeqCst)?
    if queue.event_index {
      let event = bytes.unpack_le(guest.read(ram, shifted(queue.driver, 4 + 2 * queue.size)?, 2)?, 2)?
      let ahead = (used - event - 1 + 131072) % 65536
      interrupt = ahead < (used - settled + 65536) % 65536
    } else {
      let flags = bytes.unpack_le(guest.read(ram, shifted(queue.driver, 0)?, 2)?, 2)?
      interrupt = flags.bit_and(1) == 0
    }
  }
  Ok(Settled(queue: {...queue, settled: used}, interrupt:))
}

## The bytes of the buffers the device may read, from offset, at most length.
## Only these bytes have to be RAM; otherwise it fails with Guest.
export proc read(chain: Chain, ram: guest.Memory, offset: Int, length: Int) -> Result[Bytes, Error] {
  if offset < 0 or length < 0 or offset > MAX_ADDRESS - length { return Err(fault("read offset")) }
  return Ok(b"") if length == 0
  let stop = offset + length
  var position = 0
  var chunks: List[Bytes] = []
  for buffer in chain.buffers {
    continue if buffer.writable
    let size = buffer.length
    if size <= 0 { continue }
    let end = position + size
    let start = if position > offset { position } else { offset }
    let bound = if end < stop { end } else { stop }
    if bound > start {
      let address = shifted(buffer.address, start - position)?
      chunks += [guest.read(ram, address, bound - start)?]
    }
    position = end
  }
  if chunks.len() == 0 { return Ok(b"") }
  Ok(bytes.concat(chunks))
}

## Stores data in the buffers the device may write, from offset. Fails with
## Guest, and stores nothing, when they are too short or a byte is not RAM.
export proc write(chain: Chain, ram: guest.Memory, offset: Int, data: Bytes) -> Result[Unit, Error] {
  let needed = data.len()
  if offset < 0 or offset > MAX_ADDRESS - needed { return Err(fault("write offset")) }
  let stop = offset + needed
  var position = 0
  var placements: List[Placement] = []
  for buffer in chain.buffers {
    continue unless buffer.writable
    let size = buffer.length
    if size <= 0 { continue }
    let end = position + size
    let start = if position > offset { position } else { offset }
    let bound = if end < stop { end } else { stop }
    if bound > start {
      let address = shifted(buffer.address, start - position)?
      let at = guest.locate(ram.ranges, address, bound - start)?
      placements += [Placement(at:, from: start - offset, length: bound - start)]
    }
    position = end
  }
  if stop > position { return Err(fault("write past the buffers")) }
  for placement in placements {
    ram.map.write_at(placement.at, data[placement.from .. placement.from + placement.length])?
    guest.mark(ram, placement.at, placement.length)?
  }
  Ok(())
}
