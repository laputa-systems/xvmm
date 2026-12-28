##! Drives a split virtqueue in guest memory as a guest driver does.

use memory.guest
use virtio.queue.ring

const TABLE = 65536
const AVAILABLE = 73728
const USED = 81920

## Memory no queue uses. 0x100000.
export const DATA = 1048576

## Descriptor flag: another descriptor follows.
export const NEXT = 1
## Descriptor flag: the device writes the buffer.
export const DEVICE_WRITES = 2

## A buffer of a chain.
export type Piece = {address: Int, length: Int, writable: Bool = false}

## Guest memory of 16 MiB.
export proc memory() -> Result[guest.Memory, Error] { guest.allocate(p".".resolve()?, 16777216) }

## A queue at the usual place, whose driver finished its setup.
export pure queue(size = 16, start = 0) -> ring.Queue {
  ring.Queue(size:, ready: true, descriptors: TABLE, driver: AVAILABLE, device: USED, next_available: start, next_used: start, settled: start)
}

pure little(value: Int, width: Int) -> Result[Bytes] { bytes.pack_le(value, width) }

## Writes one descriptor.
export proc descriptor(ram: guest.Memory, slot: Int, address: Int, length: Int, flags = 0, next = 0) -> Result[Unit, Error] {
  guest.write(ram, TABLE + 16 * slot, bytes.concat([bytes.pack_signed(address, 8, "little")?, little(length, 4)?, little(flags, 2)?, little(next, 2)?]))
}

## Writes a chain into consecutive descriptors.
export proc chain(ram: guest.Memory, slot: Int, pieces: List[Piece]) -> Result[Unit, Error] {
  for index in range(pieces.len()) {
    let more = index < pieces.len() - 1
    let flags = (if pieces[index].writable { DEVICE_WRITES } else { 0 }) + (if more { NEXT } else { 0 })
    descriptor(ram, slot + index, pieces[index].address, pieces[index].length, flags:, next: if more { slot + index + 1 } else { 0 })
  }
}

## Publishes heads after the first published ones; count is how many there were.
export proc offer(ram: guest.Memory, count: Int, heads: List[Int], size = 16) -> Result[Unit, Error] {
  for index in range(heads.len()) { guest.write(ram, AVAILABLE + 4 + 2 * ((count + index) % size), little(heads[index], 2)?) }
  guest.write(ram, AVAILABLE + 2, little((count + heads.len()) % 65536, 2)?)
}

## Sets the flags of the available ring; 1 asks for no interrupts.
export proc set_flags(ram: guest.Memory, flags: Int) -> Result[Unit, Error] { guest.write(ram, AVAILABLE, little(flags, 2)?) }

## Names the used entry the driver wants to hear of.
export proc want(ram: guest.Memory, entry: Int, size = 16) -> Result[Unit, Error] { guest.write(ram, AVAILABLE + 4 + 2 * size, little(entry, 2)?) }

## The request the device wants a notification for.
export proc wanted(ram: guest.Memory, size = 16) -> Result[Int, Error] { bytes.unpack_le(guest.read(ram, USED + 4 + 8 * size, 2)?, 2) }

## The used index and the used entries from first on: head and length.
export proc used(ram: guest.Memory, first: Int, count: Int, size = 16) -> Result[Str, Error] {
  let entries = collect {
    for number in range(first, first + count) {
      let entry = guest.read(ram, USED + 4 + 8 * (number % size), 8)?
      yield f"{bytes.unpack_le(entry, 4)?}:{bytes.unpack_le(entry, 4, offset: 4)?}"
    }
  }
  Ok(f"{bytes.unpack_le(guest.read(ram, USED + 2, 2)?, 2)?} [{entries.join(" ")}]")
}

## Bytes that differ from their neighbors and from other seeds.
export pure pattern(seed: Int, length: Int) -> Result[Bytes, Error] {
  bytes.from_ints([(seed * 37 + index * 7 + index / 251) % 256 for index in range(length)])
}
