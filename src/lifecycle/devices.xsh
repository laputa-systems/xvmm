##! The board's view of its virtio devices: one type for all models. This is
##! the only place that lists the models.

use contracts.device
use contracts.errors
use contracts.machine
use devices.block.block
use devices.net.nic
use devices.vsock.vsock
use memory.guest
use virtio.queue.ring

## A device model.
export enum Model { Block(block.Block), Net(nic.Nic), Vsock(vsock.Vsock) }

## A model after it served its queues, and the queues whose driver wants an interrupt.
export type Served = {model: Model, queues: List[ring.Queue], interrupts: List[Int]}

## A model with its name in the machine description.
export type Opened = {id: Str, model: Model}

## The devices that opened and the first failure that stopped opening. Every
## model in opened belongs to the caller, which releases it.
export type Opening = {opened: List[Opened], failure: Error?}

## Opens every device of a machine in the order the guest finds them, stopping
## at the first one that fails. opened holds the devices opened before it.
export proc open_all(description: machine.Machine) -> Opening {
  var opened: List[Opened] = []
  let attempt = try {
    for drive in description.drives { opened += [Opened(id: drive.id, model: Block(block.open(drive)?))] }
    for interface in description.interfaces { opened += [Opened(id: interface.id, model: Net(nic.open(interface)?))] }
    if let settings = description.vsock { opened += [Opened(id: "vsock", model: Vsock(vsock.open(settings)?))] }
  }
  let failure: Error? = match attempt {
    Ok(_) => null
    Err(problem) => problem
  }
  Opening(opened:, failure:)
}

## The virtio device type.
export pure type_number(model: Model) -> Int {
  match model { Block(_) => block.TYPE, Net(_) => nic.TYPE, Vsock(_) => vsock.TYPE }
}

## How many queues the model has.
export pure queue_count(model: Model) -> Int {
  match model { Block(_) => block.QUEUES, Net(_) => nic.QUEUES, Vsock(_) => vsock.QUEUES }
}

## The features the model offers.
export pure features(model: Model) -> Int {
  match model { Block(it) => block.features(it), Net(it) => nic.features(it), Vsock(it) => vsock.features(it) }
}

## The configuration space of the model.
export pure configuration(model: Model) -> Bytes {
  match model { Block(it) => block.configuration(it), Net(it) => nic.configuration(it), Vsock(it) => vsock.configuration(it) }
}

## Serves a queue the driver notified. scheduled marks service the board scheduled
## itself rather than a guest notification, which a device may treat apart.
export proc notify(model: Model, queues: List[ring.Queue], ram: guest.Memory, index: Int, scheduled: Bool = false) -> Result[Served, Error] {
  match model {
    Block(it) => { let done = block.notify(it, queues, ram, index)?; Ok(Served(model: Block(done.device), queues: done.queues, interrupts: done.interrupts)) }
    Net(it) => { let done = nic.notify(it, queues, ram, index)?; Ok(Served(model: Net(done.device), queues: done.queues, interrupts: done.interrupts)) }
    Vsock(it) => { let done = vsock.notify(it, queues, ram, index, scheduled:)?; Ok(Served(model: Vsock(done.device), queues: done.queues, interrupts: done.interrupts)) }
  }
}

## The host descriptors the model waits for.
export pure interests(model: Model, queues: List[ring.Queue]) -> List[device.Interest] {
  match model { Block(it) => block.interests(it, queues), Net(it) => nic.interests(it, queues), Vsock(it) => vsock.interests(it, queues) }
}

## Serves a host descriptor that became ready.
export proc ready(model: Model, queues: List[ring.Queue], ram: guest.Memory, fd: Int, events: List[Str]) -> Result[Served, Error] {
  match model {
    Block(it) => { let done = block.ready(it, queues, ram, fd, events)?; Ok(Served(model: Block(done.device), queues: done.queues, interrupts: done.interrupts)) }
    Net(it) => { let done = nic.ready(it, queues, ram, fd, events)?; Ok(Served(model: Net(done.device), queues: done.queues, interrupts: done.interrupts)) }
    Vsock(it) => { let done = vsock.ready(it, queues, ram, fd, events)?; Ok(Served(model: Vsock(done.device), queues: done.queues, interrupts: done.interrupts)) }
  }
}

## Only a successfully activated device may use the driver's feature choices.
export proc activate(model: Model, accepted: Int) -> Result[Model, Error] {
  match model {
    Net(it) => Ok(Net(nic.activate(it, accepted)?))
    else => Ok(model)
  }
}

## Returns the model as opened.
export proc reset(model: Model) -> Result[Model, Error] {
  match model { Block(it) => Ok(Block(block.reset(it)?)), Net(it) => Ok(Net(nic.reset(it)?)), Vsock(it) => Ok(Vsock(vsock.reset(it)?)) }
}

## Opens a candidate backing file. The caller still owns the original drive.
export proc open_replacement(model: Model, path: Path) -> Result[Model, Error] {
  match model {
    Block(it) => Ok(Block(block.open({...it.drive, path})?))
    else => Err(errors.VmmError.Invalid("the device is not a drive"))
  }
}

## Releases the host side of the model.
export proc close(model: Model) -> Result[Unit, Error] {
  match model { Block(it) => block.close(it), Net(it) => nic.close(it), Vsock(it) => vsock.close(it) }
}
