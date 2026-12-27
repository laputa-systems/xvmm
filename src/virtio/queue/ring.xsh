##! A split virtqueue in guest RAM. The guest writes everything here, also while
##! the device reads it: read each field once, check it, then use the copy.

use contracts.errors
use memory.guest

## The largest queue any device offers.
export const MAX_SIZE = 256

## The driver's settings and how far the device got. The addresses are guest-physical.
export type Queue = {
  size: Int = 0,
  ready: Bool = false,
  descriptors: Int = 0,
  driver: Int = 0,
  device: Int = 0,
  next_available: Int = 0,
  next_used: Int = 0,
}

## One descriptor. writable means the device writes the buffer.
export type Buffer = {address: Int, length: Int, writable: Bool}

## A request: the index of its first descriptor and its buffers in order.
export type Chain = {head: Int, buffers: List[Buffer]}

## The next request, or null when the driver has published no more.
export type Taken = {queue: Queue, chain: Chain?}

## Refuses a queue whose size, alignment or location the specification forbids.
export pure validate(_queue: Queue, _ram: List[guest.Range]) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Takes the next available request. A malformed one fails with Guest.
export proc take(_queue: Queue, _ram: guest.Memory) -> Result[Taken, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Publishes a finished request; written is the number of bytes the device wrote.
export proc finish(_queue: Queue, _ram: guest.Memory, _chain: Chain, _written: Int) -> Result[Queue, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Whether the driver wants an interrupt for the requests finished so far.
export proc wants_interrupt(_queue: Queue, _ram: guest.Memory) -> Result[Bool, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## The bytes of the buffers the device may read, from offset, at most length.
export proc read(_chain: Chain, _ram: guest.Memory, _offset: Int, _length: Int) -> Result[Bytes, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}

## Stores data in the buffers the device may write, from offset.
export proc write(_chain: Chain, _ram: guest.Memory, _offset: Int, _data: Bytes) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("virtqueues"))
}
