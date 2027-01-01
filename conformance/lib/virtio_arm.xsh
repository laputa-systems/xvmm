##! Operations that drive a virtio-mmio device from the AArch64 probe guest.
##!
##! The register windows sit at the same addresses as on x86; the queue tables
##! and request data sit above the AArch64 probe's scratch memory, and the
##! interrupt lines come from the board's device tree rather than an IOAPIC.

use arm
use probe

const WINDOWS = 3221229568
const QUEUES = arm.SCRATCH + 1048576
const STRIDE = 65536

## The queue size the scripts use.
export const SIZE = 16

## Memory for request data.
export const DATA = arm.SCRATCH + 4194304

## Descriptor flags.
export const NEXT = 1
## The device writes the buffer.
export const DEVICE_WRITES = 2

## The window of a device.
export pure window(device: Int) -> Int { WINDOWS + device * 4096 }

## The GIC interrupt id of a device: the board's SPI base plus two plus the device.
export pure intid(device: Int) -> Int { 34 + device }

## Reads a register.
export pure get(device: Int, offset: Int, width = 4) -> probe.Op { probe.read(window(device) + offset, width:) }

## Writes a register.
export pure put(device: Int, offset: Int, value: Int) -> probe.Op { probe.write(window(device) + offset, value) }

## The address of a queue's descriptor table.
export pure table(queue: Int) -> Int { QUEUES + queue * STRIDE }

## The address of a queue's available ring.
export pure available(queue: Int) -> Int { table(queue) + 16384 }

## The address of a queue's used ring.
export pure used(queue: Int) -> Int { table(queue) + 32768 }

## Negotiates VERSION_1 and the given low features.
export pure negotiate(device: Int, features = 0) -> List[probe.Op] {
  [
    put(device, 112, 0), put(device, 112, 1), put(device, 112, 3),
    put(device, 36, 0), put(device, 32, features), put(device, 36, 1), put(device, 32, 1),
    put(device, 112, 11),
  ]
}

## Tells the device where a queue is; index is its place in guest memory.
export pure configure(device: Int, queue: Int, index: Int, size = SIZE) -> List[probe.Op] {
  [
    probe.fill(table(index), STRIDE, 0),
    put(device, 48, queue), put(device, 56, size),
    put(device, 128, table(index)), put(device, 132, 0),
    put(device, 144, available(index)), put(device, 148, 0),
    put(device, 160, used(index)), put(device, 164, 0),
    put(device, 68, 1),
  ]
}

## Negotiates, sets up the queues at consecutive places from first and starts the
## device. The interrupt line is wired by the board's device tree.
export pure start(device: Int, queues = 1, first = 0, features = 0, size = SIZE) -> List[probe.Op] {
  let rings = collect { for queue in range(queues) { yield @configure(device, queue, first + queue, size:) } }
  [@negotiate(device, features:), @rings, put(device, 112, 15)]
}

## Writes one descriptor.
export pure descriptor(queue: Int, slot: Int, address: Int, length: Int, flags = 0, next = 0) -> Result[probe.Op, Error] {
  Ok(probe.copy(table(queue) + 16 * slot, bytes.concat([
    bytes.pack_signed(address, 8, "little")?, bytes.pack_le(length, 4)?, bytes.pack_le(flags, 2)?, bytes.pack_le(next, 2)?,
  ])))
}

## One buffer of a chain.
export type Buffer = {address: Int, length: Int, writable: Bool = false}

## Writes a chain of buffers into consecutive descriptors from slot on.
export pure chain(queue: Int, slot: Int, buffers: List[Buffer]) -> Result[List[probe.Op], Error] {
  let last = buffers.len() - 1
  Ok([descriptor(
    queue, slot + index, buffers[index].address, buffers[index].length,
    flags: (if buffers[index].writable { DEVICE_WRITES } else { 0 }) + (if index < last { NEXT } else { 0 }),
    next: if index < last { slot + index + 1 } else { 0 },
  )? for index in range(buffers.len())])
}

## Publishes the chain that starts at head as the count-th request; count starts at 1.
export pure offer(queue: Int, count: Int, head: Int, size = SIZE) -> List[probe.Op] {
  [
    probe.write(available(queue) + 4 + 2 * ((count - 1) % size), head, width: 2),
    probe.write(available(queue) + 2, count % 65536, width: 2),
  ]
}

## Notifies the device of a queue.
export pure notify(device: Int, queue: Int) -> probe.Op { put(device, 80, queue) }

## Waits until the device finished count requests.
export pure done(queue: Int, count: Int, ms = 2000) -> probe.Op { probe.wait_memory(used(queue) + 2, count % 65536, ms:) }

## Reports the used ring entry of the count-th request: head and length.
export pure entry(queue: Int, count: Int, size = SIZE) -> probe.Op { probe.dump(used(queue) + 4 + 8 * ((count - 1) % size), 8) }

## Waits for the interrupt line of a device to have been delivered count times.
export pure irq_wait(device: Int, count = 1, ms = 2000) -> probe.Op { arm.irq_wait(count:, intid: intid(device), ms:) }
