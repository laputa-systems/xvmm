##! A virtio socket device over Unix sockets below one host path.

use contracts.device
use contracts.errors
use contracts.machine
use memory.guest
use virtio.queue.ring

## The virtio device type.
export const TYPE = 19
## How many queues the driver finds.
export const QUEUES = 3

## A stream between a guest port and a host socket, with its flow control.
export type Connection = {
  guest_port: Int,
  host_port: Int,
  fd: Int,
  outgoing: Bytes = b"",
  peer_credit: Int = 0,
  sent: Int = 0,
  forwarded: Int = 0,
}

## The listener and its connections.
export type Vsock = {settings: machine.Vsock, listener: Int, connections: List[Connection] = []}

## The device after serving its queues, and the queues whose driver wants an interrupt.
export type Served = {device: Vsock, queues: List[ring.Queue], interrupts: List[Int]}

## Opens the host side of the device. Nothing the guest does can open more.
export proc open(_configuration: machine.Vsock) -> Result[Vsock, Error] {
  Err(errors.VmmError.Unsupported("vsock devices"))
}

## The feature bits the device offers, without VIRTIO_F_VERSION_1.
export pure features(_device: Vsock) -> Int { 0 }

## The device configuration space.
export pure configuration(_device: Vsock) -> Bytes { b"" }

## Serves the requests of a queue the driver notified. The guest cannot make
## this fail: a request it got wrong is answered or left in the queue.
export proc notify(_device: Vsock, _queues: List[ring.Queue], _ram: guest.Memory, _index: Int) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("vsock devices"))
}

## The host descriptors that can give the device work now.
export pure interests(_device: Vsock, _queues: List[ring.Queue]) -> List[device.Interest] { [] }

## Serves a host descriptor of interests that became ready.
export proc ready(_device: Vsock, _queues: List[ring.Queue], _ram: guest.Memory, _fd: Int, _events: List[Str]) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("vsock devices"))
}

## Ends every transfer and returns the device as opened.
export proc reset(device: Vsock) -> Result[Vsock, Error] { Ok(device) }

## Releases every host resource.
export proc close(_device: Vsock) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("vsock devices"))
}
