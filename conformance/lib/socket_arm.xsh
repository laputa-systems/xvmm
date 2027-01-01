##! Packets of the AArch64 probe guest's socket device, which is device 0 with
##! receive queue 0, transmit queue 1 and event queue 2.

use arm
use probe
use virtio_arm as virtio

## The packet kinds.
export const REQUEST = 1
## Accepts a request.
export const RESPONSE = 2
## Ends a connection at once.
export const RESET = 3
## Announces that a side will not send or receive any more.
export const SHUTDOWN = 4
## Carries data.
export const DATA = 5
## Tells the peer about free buffer space.
export const CREDIT = 6

## The address of the guest.
export const GUEST = 3
## The address of the host.
export const HOST = 2

const HEADER = 44
const BUFFER = 8192
const RECEIVE = 0
const TRANSMIT = 1
const EVENT = 2

## A packet from the guest. room is the buffer space the guest says it has and
## taken the number of bytes it has consumed.
export type Packet = {
  kind: Int,
  port: Int = 1000,
  peer: Int = 5000,
  data: Bytes = b"",
  flags: Int = 0,
  source: Int = GUEST,
  target: Int = HOST,
  room: Int = 65536,
  taken: Int = 0,
  type: Int = 1,
}

pure arrival(count: Int) -> Int { virtio.DATA + 1048576 + (count - 1) % virtio.SIZE * BUFFER }

pure departure(count: Int) -> Int { virtio.DATA + 2097152 + (count - 1) % virtio.SIZE * 65536 }

## The address of the event the device reports.
## The address of the event the device reports, in the arm64 probe's scratch memory.
export const NEWS = arm.SCRATCH + 524288

## Offers the buffer for the count-th packet from the host.
export pure expect(count: Int) -> Result[List[probe.Op], Error] {
  let slot = (count - 1) % virtio.SIZE
  Ok([
    probe.fill(arrival(count), HEADER, 238), @virtio.chain(RECEIVE, slot, [virtio.Buffer(address: arrival(count), length: BUFFER, writable: true)])?,
    @virtio.offer(RECEIVE, count, slot),
  ])
}

## Offers the buffer for the count-th event.
export pure heed(count: Int) -> Result[List[probe.Op], Error] {
  Ok([
    probe.fill(NEWS, 4, 238), @virtio.chain(EVENT, 0, [virtio.Buffer(address: NEWS, length: 4, writable: true)])?, @virtio.offer(EVENT, count, 0),
    virtio.notify(0, EVENT),
  ])
}

## Starts the device with a buffer for each of the first 16 packets and one event.
export pure start() -> Result[List[probe.Op], Error] {
  let buffers = collect { for count in range(1, virtio.SIZE + 1) { yield @expect(count)? } }
  Ok([
    @virtio.start(0, queues: 3), @buffers, virtio.notify(0, RECEIVE), @heed(1)?,
  ])
}

## The bytes of a packet.
export pure encode(packet: Packet) -> Result[Bytes, Error] {
  Ok(bytes.concat([
    bytes.pack_le(packet.source, 8)?, bytes.pack_le(packet.target, 8)?, bytes.pack_le(packet.port, 4)?, bytes.pack_le(packet.peer, 4)?,
    bytes.pack_le(packet.data.len(), 4)?, bytes.pack_le(packet.type, 2)?, bytes.pack_le(packet.kind, 2)?, bytes.pack_le(packet.flags, 4)?,
    bytes.pack_le(packet.room, 4)?, bytes.pack_le(packet.taken, 4)?, packet.data,
  ]))
}

## Sends the count-th packet. answers names the packet from the host whose port
## the packet goes to; zero means the port in the packet.
export pure send(count: Int, packet: Packet, answers = 0) -> Result[List[probe.Op], Error] {
  let data = encode(packet)?
  let slot = (count - 1) % virtio.SIZE
  let at = departure(count)
  Ok([
    probe.copy(at, data), @(if answers == 0 { [] } else { [probe.move(at + 20, arrival(answers) + 16, 4)] }),
    @virtio.chain(TRANSMIT, slot, [virtio.Buffer(address: at, length: data.len())])?, @virtio.offer(TRANSMIT, count, slot),
    virtio.notify(0, TRANSMIT), probe.wait_reach(virtio.used(TRANSMIT) + 2, count),
  ])
}

## Waits for the count-th packet from the host and reports its addresses, its
## port on the guest, length, kind and flags.
export pure received(count: Int, ms = 2000) -> List[probe.Op] {
  let at = arrival(count)
  [probe.wait_reach(virtio.used(RECEIVE) + 2, count, ms:), probe.dump(at, 16), probe.read(at + 20), probe.dump(at + 24, 12)]
}

## Reports whether the count-th packet carries the data.
export pure check(count: Int, data: Bytes) -> probe.Op { probe.match_bytes(arrival(count) + HEADER, data) }

## Reports how much of the guest's data the host has taken.
export pure taken(count: Int) -> probe.Op { probe.read(arrival(count) + 40) }

## Reports whether any packet follows the count-th within a short time.
export pure quiet(count: Int) -> List[probe.Op] { [probe.pause(100), probe.read(virtio.used(RECEIVE) + 2, width: 2)] }
