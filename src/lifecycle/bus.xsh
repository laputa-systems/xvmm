##! How the guest reaches the virtio devices: register windows or PCI functions.

use contracts.layout
use host.kvm
use lifecycle.devices
use virtio.mmio.transport
use virtio.pci.space
use virtio.queue.ring

## Window N and function N belong to device N.
export enum Bus { Windows(List[transport.Transport]), Pci(space.Space) }

## What an access asks a device to do.
export enum Event { Nothing, Activate(Int), Reset(Int), Notify(space.NotifiedQueue) }

## The bus after a read.
export type Reading = {bus: Bus, value: Bytes}

## The bus after a write.
export type Written = {bus: Bus, event: Event}

## The bus as the guest finds it.
export pure fresh(models: List[devices.Model], pci: Bool) -> Result[Bus, Error] {
  if pci {
    return Ok(Pci(space.fresh([
      space.Kind(device_type: devices.type_number(model), features: devices.features(model), queue_count: devices.queue_count(model)) for model in models
    ])?))
  }
  Ok(Windows([transport.fresh(devices.type_number(model), devices.features(model), devices.queue_count(model)) for model in models]))
}

## The address of a register window.
export pure window(device: Int) -> Int { layout.MMIO_DEVICES + device * layout.MMIO_DEVICE_SIZE }

pure device_at(windows: List[transport.Transport], address: Int) -> Int? {
  let device = (address - layout.MMIO_DEVICES) / layout.MMIO_DEVICE_SIZE
  if address >= layout.MMIO_DEVICES and device < windows.len() { device } else { null }
}

pure with_window(windows: List[transport.Transport], device: Int, changed: transport.Transport) -> Bus {
  Windows([if index == device { changed } else { windows[index] } for index in range(windows.len())])
}

## The mask negotiated on this transport, including common virtio bits.
export pure accepted(bus: Bus, device: Int) -> Int {
  match bus {
    Windows(windows) => windows[device].accepted
    Pci(it) => it.functions[device].accepted
  }
}

## Whether the device may still serve host events and queued notifications.
export pure active(bus: Bus, device: Int) -> Bool {
  match bus {
    Windows(windows) => transport.active(windows[device])
    Pci(it) => space.active(it, device)
  }
}

## The queues of a device.
export pure queues(bus: Bus, device: Int) -> List[ring.Queue] {
  match bus {
    Windows(windows) => windows[device].queues
    Pci(it) => it.functions[device].queues
  }
}

## The bus after a device served its queues.
export pure with_queues(bus: Bus, device: Int, served: List[ring.Queue]) -> Bus {
  match bus {
    Windows(windows) => with_window(windows, device, {...windows[device], queues: served})
    Pci(it) => Pci(space.with_queues(it, device, served))
  }
}

## Marks a device whose queues it cannot use.
export pure failed(bus: Bus, device: Int) -> Bus {
  match bus {
    Windows(windows) => with_window(windows, device, transport.failed(windows[device]))
    Pci(it) => Pci(space.failed(it, device))
  }
}

## Reads an address outside RAM.
export pure read(bus: Bus, models: List[devices.Model], address: Int, width: Int) -> Result[Reading, Error] {
  match bus {
    Windows(windows) => {
      guard let device = device_at(windows, address) else { return Ok(Reading(bus:, value: bytes.zero(width)?)) }
      let value = transport.read(windows[device], devices.configuration(models[device]), address % layout.MMIO_DEVICE_SIZE, width)?
      Ok(Reading(bus:, value:))
    }
    Pci(it) => {
      let done = space.read(it, [devices.configuration(model) for model in models], address, width)?
      Ok(Reading(bus: Pci(done.space), value: done.value))
    }
  }
}

proc deliver(vm: kvm.Vm, messages: List[space.Message]) {
  for message in messages { kvm.signal(vm, message.address, message.data) }
}

proc settled(vm: kvm.Vm, done: space.Written) -> Result[Written] {
  deliver(vm, done.messages)
  let event = match done.event {
    space.Nothing => Nothing
    space.Activate(device) => Activate(device)
    space.Reset(device) => Reset(device)
    space.Notify(notified) => Notify(notified)
  }
  Ok(Written(bus: Pci(done.space), event:))
}

## Writes an address outside RAM.
export proc write(bus: Bus, vm: kvm.Vm, address: Int, data: Bytes) -> Result[Written, Error] {
  match bus {
    Windows(windows) => {
      guard let device = device_at(windows, address) else { return Ok(Written(bus:, event: Nothing)) }
      let done = transport.write(windows[device], address % layout.MMIO_DEVICE_SIZE, data)?
      let event = match done.event {
        transport.Nothing => Nothing
        transport.Activate => Activate(device)
        transport.Reset => Reset(device)
        transport.Notify(queue) => Notify(space.NotifiedQueue(device:, queue:))
      }
      Ok(Written(bus: with_window(windows, device, done.transport), event:))
    }
    Pci(it) => settled(vm, space.write(it, address, data)?)
  }
}

## Returns the bus after the read. Unclaimed ports read as zero.
export pure read_port(bus: Bus, models: List[devices.Model], port: Int, width: Int) -> Result[Reading, Error] {
  if let Pci(it) = bus {
    if space.owns_port(port) {
      let done = space.read_port(it, [devices.configuration(model) for model in models], port, width)?
      return Ok(Reading(bus: Pci(done.space), value: done.value))
    }
  }
  Ok(Reading(bus:, value: bytes.zero(width)?))
}

## Writes a port the bus answers; null means that it is not one.
export proc write_port(bus: Bus, vm: kvm.Vm, port: Int, data: Bytes) -> Result[Written?, Error] {
  if let Pci(it) = bus { if space.owns_port(port) { return Ok(settled(vm, space.write_port(it, port, data)?)?) } }
  Ok(null)
}

## Tells the driver that a device used buffers of the queues.
export proc interrupt(bus: Bus, vm: kvm.Vm, device: Int, served: List[Int]) -> Result[Bus, Error] {
  return Ok(bus) when served.is_empty()
  match bus {
    Windows(windows) => {
      kvm.pulse_line(vm, layout.FIRST_DEVICE_LINE + device)
      Ok(with_window(windows, device, transport.interrupted(windows[device])))
    }
    Pci(it) => {
      let done = space.interrupted(it, device, served)?
      deliver(vm, done.messages)
      Ok(Pci(done.space))
    }
  }
}

## Tells the driver that the configuration of a device changed.
export proc reconfigure(bus: Bus, vm: kvm.Vm, device: Int) -> Result[Bus, Error] {
  match bus {
    Windows(windows) => {
      kvm.pulse_line(vm, layout.FIRST_DEVICE_LINE + device)
      Ok(with_window(windows, device, transport.reconfigured(windows[device])))
    }
    Pci(it) => {
      let done = space.reconfigured(it, device)?
      deliver(vm, done.messages)
      Ok(Pci(done.space))
    }
  }
}
