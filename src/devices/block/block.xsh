##! A virtio block device over a host file or block device.
##!
##! A request is a 16-byte header, any number of data buffers and one status
##! byte the device writes. A chain that is no request is finished with length 0
##! and nothing is written to it.

use contracts.device
use contracts.errors
use contracts.machine
use memory.guest
use virtio.queue.ring

## The virtio device type.
export const TYPE = 2
## How many queues the driver finds.
export const QUEUES = 1

## An open drive.
export type Block = {drive: machine.Drive, file: FsFile, sectors: Int}

## The device after serving its queues, and the queues whose driver wants an interrupt.
export type Served = {device: Block, queues: List[ring.Queue], interrupts: List[Int]}

## Opens the host side of the device with host.files. Nothing the guest does can
## open more.
export proc open(_configuration: machine.Drive) -> Result[Block, Error] {
  Err(errors.VmmError.Unsupported("block devices"))
}

## The feature bits the device offers, without VIRTIO_F_VERSION_1.
export pure features(_device: Block) -> Int { 0 }

## The device configuration space.
export pure configuration(_device: Block) -> Bytes { b"" }

## Serves the requests of a queue the driver notified. The guest cannot make
## this fail: a request it got wrong is answered or left in the queue.
export proc notify(_device: Block, _queues: List[ring.Queue], _ram: guest.Memory, _index: Int) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("block devices"))
}

## The host descriptors that can give the device work now.
export pure interests(_device: Block, _queues: List[ring.Queue]) -> List[device.Interest] { [] }

## Serves a host descriptor of interests that became ready.
export proc ready(_device: Block, _queues: List[ring.Queue], _ram: guest.Memory, _fd: Int, _events: List[Str]) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("block devices"))
}

## Ends every transfer and returns the device as opened.
export proc reset(device: Block) -> Result[Block, Error] { Ok(device) }

## Releases every host resource.
export proc close(_device: Block) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("block devices"))
}
