##! A virtio network device over a TAP interface the operator named.

use contracts.device
use contracts.errors
use contracts.machine
use memory.guest
use virtio.queue.ring

## The virtio device type.
export const TYPE = 1
## How many queues the driver finds.
export const QUEUES = 2

## An open interface. received holds a frame the guest has no buffer for yet.
## Activation latches the negotiated features until reset.
export type Nic = {interface: machine.NetworkInterface, tap: Int, received: Bytes = b"", accepted: Int? = null}

## The device after serving its queues, and the queues whose driver wants an interrupt.
export type Served = {device: Nic, queues: List[ring.Queue], interrupts: List[Int]}

## Opens the host side of the device. Nothing the guest does can open more.
export proc open(_configuration: machine.NetworkInterface) -> Result[Nic, Error] {
  Err(errors.VmmError.Unsupported("network devices"))
}

## Configure TAP before advertising readiness, even when no offloads were selected.
export proc activate(_device: Nic, _accepted: Int) -> Result[Nic, Error] {
  Err(errors.VmmError.Unsupported("network devices"))
}

## The feature bits the device offers, without VIRTIO_F_VERSION_1.
export pure features(_device: Nic) -> Int { 0 }

## The device configuration space.
export pure configuration(_device: Nic) -> Bytes { b"" }

## Serves the requests of a queue the driver notified. The guest cannot make
## this fail: a request it got wrong is answered or left in the queue.
export proc notify(_device: Nic, _queues: List[ring.Queue], _ram: guest.Memory, _index: Int) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("network devices"))
}

## The host descriptors that can give the device work now.
export pure interests(_device: Nic, _queues: List[ring.Queue]) -> List[device.Interest] { [] }

## Serves a host descriptor of interests that became ready.
export proc ready(_device: Nic, _queues: List[ring.Queue], _ram: guest.Memory, _fd: Int, _events: List[Str]) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("network devices"))
}

## Ends every transfer and returns the device as opened.
export proc reset(device: Nic) -> Result[Nic, Error] { Ok({...device, received: b"", accepted: null}) }

## Releases every host resource.
export proc close(_device: Nic) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("network devices"))
}
