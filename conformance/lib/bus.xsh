##! Operations that drive a virtio device on the PCI root from the probe guest.
##! The guest reads the address of a device's registers and keeps it as a base.

use disk
use probe
use virtio

const CONFIGURATION = 4005560320
const ADDRESS_PORT = 3320
const DATA_PORT = 3324
const TABLE = 32768
const PENDING = 294912
const LAPIC = 4276092928

## Where the message-signaled interrupt capability is in the configuration space.
export const MSIX = 152

## The configuration space of a function on the memory-mapped path.
export pure space(slot: Int, offset = 0, number = 0) -> Int { CONFIGURATION + number * 1048576 + slot * 32768 + offset }

## Reads four bytes of the configuration space through the I/O ports.
export pure by_port(slot: Int, offset = 0) -> List[probe.Op] {
  [probe.port_out(ADDRESS_PORT, 2147483648 + slot * 2048 + offset, width: 4), probe.port_in(DATA_PORT, width: 4)]
}

## A register of the device whose address is in base number slot.
export pure register(slot: Int, offset: Int) -> Int { probe.from_base(slot, offset) }

## Turns the registers of a device on or off.
export pure decode(slot: Int, on: Bool) -> probe.Op { probe.write(space(slot, offset: 4), if on { 6 } else { 0 }, width: 2) }

## Turns the registers on and remembers where they are.
export pure open(slot: Int) -> List[probe.Op] { [decode(slot, true), probe.load_base(slot, space(slot, offset: 16))] }

## Writes the status of the device.
export pure status(slot: Int, value: Int) -> probe.Op { probe.write(register(slot, 20), value, width: 1) }

## Reads the status of the device.
export pure state(slot: Int) -> probe.Op { probe.read(register(slot, 20), width: 1) }

pure address(slot: Int, offset: Int, value: Int) -> List[probe.Op] {
  [probe.write(register(slot, offset), value), probe.write(register(slot, offset + 4), 0)]
}

## Accepts VERSION_1 and the given low features.
export pure negotiate(slot: Int, features = 0) -> List[probe.Op] {
  [
    status(slot, 0), status(slot, 1), status(slot, 3),
    probe.write(register(slot, 8), 0), probe.write(register(slot, 12), features), probe.write(register(slot, 8), 1), probe.write(register(slot, 12), 1),
    status(slot, 11),
  ]
}

## Tells the device where queue 0 is; index is its place in guest memory.
export pure configure(slot: Int, index: Int, message = 1) -> List[probe.Op] {
  [
    probe.fill(virtio.table(index), 65536, 0), probe.write(register(slot, 22), 0, width: 2), probe.write(register(slot, 24), virtio.SIZE, width: 2),
    probe.write(register(slot, 26), message, width: 2), @address(slot, 32, virtio.table(index)), @address(slot, 40, virtio.available(index)),
    @address(slot, 48, virtio.used(index)), probe.write(register(slot, 28), 1, width: 2),
  ]
}

## Makes a message raise a vector; masked holds it back.
export pure message(slot: Int, entry: Int, vector: Int, masked = false) -> List[probe.Op] {
  let at = TABLE + entry * 16
  [
    probe.write(register(slot, at), LAPIC), probe.write(register(slot, at + 4), 0), probe.write(register(slot, at + 8), vector),
    probe.write(register(slot, at + 12), if masked { 1 } else { 0 }),
  ]
}

## Holds a message back or releases it.
export pure mask(slot: Int, entry: Int, masked: Bool) -> probe.Op {
  probe.write(register(slot, TABLE + entry * 16 + 12), if masked { 1 } else { 0 })
}

## Reports the messages that wait.
export pure pending(slot: Int) -> probe.Op { probe.read(register(slot, PENDING), width: 8) }

## Writes the control word of the message-signaled interrupts.
export pure control(slot: Int, enabled: Bool, masked = false) -> probe.Op {
  probe.write(space(slot, offset: MSIX + 2), (if enabled { 32768 } else { 0 }) + (if masked { 16384 } else { 0 }), width: 2)
}

## Opens the device in a slot, gives it queue 0 at place index and starts it.
export pure start(slot = 1, index = 0, features = 0) -> List[probe.Op] {
  [
    @open(slot), @message(slot, 0, probe.VECTOR + 8 + slot), @message(slot, 1, probe.VECTOR + slot), control(slot, true),
    @negotiate(slot, features:), @configure(slot, index), status(slot, 15),
  ]
}

## Notifies the device of queue 0.
export pure notify(slot = 1) -> probe.Op { probe.write(register(slot, 24576), 0, width: 2) }

## Performs one block request on the device in a slot; its queue is at place slot - 1.
export pure perform(count: Int, request: disk.Request, slot = 1) -> Result[List[probe.Op], Error] {
  Ok([@disk.queue(slot - 1, count, request)?, notify(slot:), virtio.done(slot - 1, count), @disk.outcome(slot - 1, count)])
}
