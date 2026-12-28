##! A split virtqueue in guest RAM. The guest writes everything here, also while
##! the device reads it: read each field once, check it, then use the copy.

use contracts.errors
use memory.guest

## The largest queue any device offers.
export const MAX_SIZE = 256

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

## The next request, or null when the driver has published no more.
export type Taken = {queue: Queue, chain: Chain?}

## Refuses a queue whose size, alignment or location the specification forbids
## with Guest.
export pure validate(_queue: Queue, _ram: List[guest.Range]) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Takes the next available request. A chain that never ends stops after size
## buffers. An index outside the table, or more requests than the queue holds,
## fails with Guest and the request stays available. With event indexes, an empty
## queue asks the driver to notify the next request and then looks again, because
## the driver may have published one before it could see that. Buffers are not
## checked against RAM here.
export proc take(_queue: Queue, _ram: guest.Memory) -> Result[Taken, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Publishes a finished request: the entry first, then the index. written is the
## number of bytes the device wrote.
export proc finish(_queue: Queue, _ram: guest.Memory, _chain: Chain, _written: Int) -> Result[Queue, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## A queue after a batch, and whether the driver wants an interrupt for it.
export type Settled = {queue: Queue, interrupt: Bool}

## Ends a batch of finished requests. With event indexes the driver names the
## entry it wants to hear of; without them any finished request interrupts,
## unless the available ring's flags say no.
export proc settle(_queue: Queue, _ram: guest.Memory) -> Result[Settled, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## The bytes of the buffers the device may read, from offset, at most length.
## Only these bytes have to be RAM; otherwise it fails with Guest.
export proc read(_chain: Chain, _ram: guest.Memory, _offset: Int, _length: Int) -> Result[Bytes, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Stores data in the buffers the device may write, from offset. Fails with
## Guest, and stores nothing, when they are too short or a byte is not RAM.
export proc write(_chain: Chain, _ram: guest.Memory, _offset: Int, _data: Bytes) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}
