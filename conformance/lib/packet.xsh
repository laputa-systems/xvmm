##! Frames of the probe guest: the network device is device 0, with receive queue
##! 0 and transmit queue 1.

use guest
use probe
use virtio

## Bytes before each frame in guest memory.
export const HEADER = 12

## A receive buffer that holds the largest frame.
export const WHOLE = 65562

const RECEIVE = 0
const TRANSMIT = 1
const GUEST = b"\x06\x00\xc0\xa8\x00\x02"
const HOST = b"\x02\x00\x00\x00\x00\x01"

## A frame from the guest with an experimental protocol number.
export pure outgoing(payload: Bytes) -> Bytes { bytes.concat([HOST, GUEST, b"\x88\xb5", payload]) }

## A frame to the guest.
export pure incoming(payload: Bytes) -> Bytes { bytes.concat([GUEST, HOST, b"\x88\xb5", payload]) }

## Memory for the count-th buffer, 128 KiB apart.
export pure place(count: Int) -> Int { virtio.DATA + 4194304 + count * 131072 }

## Starts the device.
export pure start(features = 0) -> List[probe.Op] { virtio.start(0, queues: 2, features:) }

## Offers a chain of buffers for transmission as the count-th request.
export pure offer(count: Int, buffers: List[virtio.Buffer]) -> Result[List[probe.Op], Error] {
  Ok([@virtio.chain(TRANSMIT, count % 4 * 4, buffers)?, @virtio.offer(TRANSMIT, count, count % 4 * 4), virtio.notify(0, TRANSMIT)])
}

## Reports how the count-th transmission ended.
export pure sent(count: Int) -> List[probe.Op] { [virtio.done(TRANSMIT, count), virtio.entry(TRANSMIT, count)] }

## Sends a frame from one buffer.
export pure send(count: Int, frame: Bytes) -> Result[List[probe.Op], Error] {
  let at = place(16 + count % 4)
  Ok([probe.copy(at, bytes.concat([bytes.zero(HEADER)?, frame])), @offer(count, [virtio.Buffer(address: at, length: HEADER + frame.len())])?, @sent(count)])
}

## Offers a buffer for the count-th frame from the host.
export pure expect(count: Int, length = WHOLE) -> Result[List[probe.Op], Error] {
  Ok([
    @virtio.chain(RECEIVE, count % virtio.SIZE, [virtio.Buffer(address: place(count % virtio.SIZE), length:, writable: true)])?,
    @virtio.offer(RECEIVE, count, count % virtio.SIZE), virtio.notify(0, RECEIVE),
  ])
}

## Waits until count frames arrived.
export pure arrived(count: Int) -> probe.Op { virtio.done(RECEIVE, count) }

## Reports the header of the count-th frame and whether it is the one given.
export pure check(count: Int, frame: Bytes) -> List[probe.Op] {
  let at = place(count % virtio.SIZE)
  [virtio.entry(RECEIVE, count), probe.dump(at, HEADER), probe.match_bytes(at + HEADER, frame)]
}

## Waits for the count-th frame and checks it.
export pure received(count: Int, frame: Bytes) -> List[probe.Op] { [arrived(count), @check(count, frame)] }

## A machine with the interface tap0.
export pure machine() -> guest.Machine { guest.Machine(tap: "tap0") }
