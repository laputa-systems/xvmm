##! The PCI bus with one virtio function per device: configuration space through
##! the ports 0xcf8 and 0xcfc and through the window at layout.PCI_CONFIG, the
##! BARs and the MSI-X tables.

use contracts.errors
use virtio.queue.ring

## What a device offers. features excludes VIRTIO_F_VERSION_1.
export type Kind = {device_type: Int, features: Int, queue_count: Int}

## One function. accepted is the feature mask chosen by the driver.
export type Function = {kind: Kind, queues: List[ring.Queue], accepted: Int = 0}

## The bus. Device N of the machine is function N.
export type Space = {functions: List[Function]}

## Whether the driver has started this function and it still accepts work.
export pure active(_space: Space, _device: Int) -> Bool { false }

## What an access asks a device to do.
export enum Event { Nothing, Activate(Int), Reset(Int), Notify(NotifiedQueue) }

## A queue the driver notified.
export type NotifiedQueue = {device: Int, queue: Int}

## The bus after a read, which can acknowledge an interrupt.
export type Reading = {space: Space, value: Bytes}

## The bus after a write. messages are MSI-X messages the write unmasked.
export type Written = {space: Space, event: Event, messages: List[Message]}

## A message-signaled interrupt.
export type Message = {address: Int, data: Int}

## The bus after an interrupt. messages is empty while the vector is masked.
export type Raised = {space: Space, messages: List[Message]}

## The bus as the guest finds it.
export pure fresh(_kinds: List[Kind]) -> Result[Space, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}

## Reads an address outside RAM. configurations holds the configuration space of
## each device. Addresses of nothing read zeros.
export pure read(_space: Space, _configurations: List[Bytes], _address: Int, _width: Int) -> Result[Reading, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}

## Writes an address outside RAM. A device that starts gets its queues with
## event_index set when the driver accepted VIRTIO_F_EVENT_IDX.
export pure write(_space: Space, _address: Int, _data: Bytes) -> Result[Written, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}

## Whether the bus answers a port: 0xcf8 to 0xcff.
export pure owns_port(port: Int) -> Bool { port >= 3320 and port < 3328 }

## Indirect BAR reads through PCI_CFG have the same device data and side effects as MMIO.
export pure read_port(_space: Space, _configurations: List[Bytes], _port: Int, _width: Int) -> Result[Reading, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}

## Writes a port of owns_port.
export pure write_port(_space: Space, _port: Int, _data: Bytes) -> Result[Written, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}

## The bus after a device served its queues.
export pure with_queues(_space: Space, _device: Int, _queues: List[ring.Queue]) -> Space { _space }

## Marks a device whose queues it cannot use.
export pure failed(_space: Space, _device: Int) -> Space { _space }

## Records that a device used buffers of the queues.
export pure interrupted(_space: Space, _device: Int, _queues: List[Int]) -> Result[Raised, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}

## Records that the configuration of a device changed.
export pure reconfigured(_space: Space, _device: Int) -> Result[Raised, Error] {
  Err(errors.VmmError.Unsupported("the PCI transport"))
}
