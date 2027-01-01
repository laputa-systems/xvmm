##! Block requests of the AArch64 probe guest. Queue N belongs to device N.

use arm
use guest
use probe
use virtio_arm as virtio

## Reads sectors.
export const READ = 0
## Writes sectors.
export const WRITE = 1
## Makes earlier writes durable.
export const FLUSH = 4
## Asks for the name of the disk.
export const IDENTIFY = 8

const HEADERS = arm.SCRATCH + 3145728
const SLOTS = 5

## The bytes of a sector.
export const SECTOR = 512

## A request; length is in bytes.
export type Request = {kind: Int, sector: Int = 0, address: Int = virtio.DATA, length: Int = SECTOR}

## Where the header of the count-th request of a device is; its status follows after 16 bytes.
export pure header(device: Int, count: Int) -> Int { HEADERS + device * 4096 + (count - 1) % SLOTS * 64 }

## The first descriptor of the count-th request.
export pure slot(count: Int) -> Int { (count - 1) % SLOTS * 3 }

## Writes a request header and a status byte no device returns.
export pure prepare(device: Int, count: Int, kind: Int, sector: Int) -> Result[List[probe.Op], Error] {
  let at = header(device, count)
  Ok([probe.copy(at, bytes.concat([bytes.pack_le(kind, 4)?, bytes.zero(4)?, bytes.pack_signed(sector, 8, "little")?])), probe.write(at + 16, 238, width: 1)])
}

## Writes the chain of a request without offering it to the device.
export pure describe(device: Int, count: Int, request: Request) -> Result[List[probe.Op], Error] {
  let at = header(device, count)
  var buffers = [virtio.Buffer(address: at, length: 16)]
  if request.kind != FLUSH { buffers += [virtio.Buffer(address: request.address, length: request.length, writable: request.kind != WRITE)] }
  buffers += [virtio.Buffer(address: at + 16, length: 1, writable: true)]
  Ok([
    @prepare(device, count, request.kind, request.sector)?,
    @virtio.chain(device, slot(count), buffers)?,
  ])
}

## Puts a request into the ring without a notification.
export pure queue(device: Int, count: Int, request: Request) -> Result[List[probe.Op], Error] {
  Ok([@describe(device, count, request)?, @virtio.offer(device, count, slot(count))])
}

## Reports the used entry and the status of the count-th request.
export pure outcome(device: Int, count: Int) -> List[probe.Op] {
  [virtio.entry(device, count), probe.read(header(device, count) + 16, width: 1)]
}

## Performs one request and reports its outcome.
export pure perform(device: Int, count: Int, request: Request) -> Result[List[probe.Op], Error] {
  Ok([@queue(device, count, request)?, virtio.notify(device, 0), virtio.done(device, count), @outcome(device, count)])
}

## Performs requests one after another; the first is number first.
export pure all(requests: List[Request], device = 0, first = 1) -> Result[List[probe.Op], Error] {
  Ok(collect { for index in range(requests.len()) { yield @perform(device, first + index, requests[index])? } })
}

## Offers requests with one notification and reports their outcomes in order.
export pure together(requests: List[Request], device = 0, first = 1) -> Result[List[probe.Op], Error] {
  let numbers = range(first, first + requests.len()) |> collect
  let offered = collect { for number in numbers { yield @queue(device, number, requests[number - first])? } }
  let outcomes = collect { for number in numbers { yield @outcome(device, number) } }
  Ok([@offered, virtio.notify(device, 0), virtio.done(device, numbers[-1]), @outcomes])
}

## A machine with one writable disk.
export pure machine() -> guest.Machine { guest.Machine(disks: [guest.Disk()]) }
