##! The register window of a virtio-mmio device, version 2.

use contracts.errors
use virtio.queue.ring

# The page of features that holds VIRTIO_F_VERSION_1.
const VERSION_1 = 4294967296
const PAGE = 4294967296
# VIRTIO_F_EVENT_IDX.
const EVENT_INDEX = 536870912

const ACKNOWLEDGE = 1
const DRIVER = 2
const DRIVER_OK = 4
const FEATURES_OK = 8
# The device asks for a reset; the driver gave up.
const NEEDS_RESET = 64
const FAILED = 128

## What the device offers and what the driver chose. features excludes VERSION_1.
export type Transport = {
  device_type: Int,
  features: Int,
  queues: List[ring.Queue],
  status: Int = 0,
  offered_page: Int = 0,
  accepted_page: Int = 0,
  accepted: Int = 0,
  selected: Int = 0,
  interrupt: Int = 0,
  generation: Int = 0,
}

## What a register write asks the device to do.
export enum Event { Nothing, Activate, Reset, Notify(Int) }

## The transport after a write.
export type Written = {transport: Transport, event: Event}

## A transport as the driver finds it after power-on or reset.
export pure fresh(device_type: Int, features: Int, queue_count: Int) -> Transport {
  Transport(device_type:, features:, queues: [ring.Queue(size: ring.MAX_SIZE) for _ in range(queue_count)])
}

## Whether the driver finished its setup.
export pure active(transport: Transport) -> Bool { transport.status.bit_and(DRIVER_OK + NEEDS_RESET + FAILED) == DRIVER_OK }

## Reads a register or the device configuration. Other accesses read zeros.
export pure read(transport: Transport, configuration: Bytes, offset: Int, width: Int) -> Result[Bytes, Error] {
  if offset >= 256 {
    let at = offset - 256
    let end = if at + width < configuration.len() { at + width } else { configuration.len() }
    return Ok(if at >= end { bytes.zero(width)? } else { bytes.concat([configuration[at..end], bytes.zero(width - (end - at))?]) })
  }
  return Ok(bytes.zero(width)?) unless width == 4
  let queue = selected_queue(transport)
  let value = match offset {
    0 => 1953655158
    4 => 2
    8 => transport.device_type
    16 => match transport.offered_page {
      0 => transport.features % PAGE
      1 => (transport.features + VERSION_1) / PAGE % PAGE
      else => 0
    }
    52 => if queue == null { 0 } else { ring.MAX_SIZE }
    68 => if queue?.ready ?? false { 1 } else { 0 }
    96 => transport.interrupt
    112 => transport.status
    252 => transport.generation
    else => 0
  }
  Ok(bytes.pack_le(value, 4)?)
}

pure selected_queue(transport: Transport) -> ring.Queue? {
  if transport.selected < transport.queues.len() { transport.queues[transport.selected] } else { null }
}

pure quiet(transport: Transport) -> Written { {transport, event: Nothing} }

pure low(before: Int, value: Int) -> Int {
  let previous = ((before % PAGE) + PAGE) % PAGE
  before - previous + value
}

pure high(before: Int, value: Int) -> Int {
  let previous = ((before % PAGE) + PAGE) % PAGE
  let signed = if value >= 2147483648 { value - PAGE } else { value }
  signed * PAGE + previous
}

pure configure(transport: Transport, offset: Int, value: Int) -> Transport {
  guard let queue = selected_queue(transport) else { return transport }
  let changed = match offset {
    56 => {...queue, size: value % 65536}
    68 => {...queue, ready: value == 1}
    128 => {...queue, descriptors: low(queue.descriptors, value)}
    132 => {...queue, descriptors: high(queue.descriptors, value)}
    144 => {...queue, driver: low(queue.driver, value)}
    148 => {...queue, driver: high(queue.driver, value)}
    160 => {...queue, device: low(queue.device, value)}
    164 => {...queue, device: high(queue.device, value)}
    else => queue
  }
  {...transport, queues: [if index == transport.selected { changed } else { transport.queues[index] } for index in range(transport.queues.len())]}
}

pure change_status(transport: Transport, value: Int) -> Written {
  return {transport: fresh(transport.device_type, transport.features, transport.queues.len()), event: Reset} when value == 0
  if value.bit_and(FAILED) != 0 { return quiet({...transport, status: transport.status.bit_or(FAILED)}) }
  let next = {...transport, status: value}
  let started = [{...queue, event_index: transport.accepted.bit_and(EVENT_INDEX) != 0} for queue in transport.queues]
  match transport.status {
    0 => quiet(if value == ACKNOWLEDGE { next } else { transport })
    1 => quiet(if value == ACKNOWLEDGE + DRIVER { next } else { transport })
    3 => quiet(if value == ACKNOWLEDGE + DRIVER + FEATURES_OK { next } else { transport })
    11 => if value == ACKNOWLEDGE + DRIVER + FEATURES_OK + DRIVER_OK { {transport: {...next, queues: started}, event: Activate} } else { quiet(transport) }
    else => quiet(transport)
  }
}

## Writes a register. A write the current status does not allow has no effect.
export pure write(transport: Transport, offset: Int, value: Bytes) -> Result[Written, Error] {
  return Ok(quiet(transport)) unless value.len() == 4
  let number = bytes.unpack_le(value, 4)?
  let status = transport.status
  let negotiating = status == ACKNOWLEDGE + DRIVER
  let configuring = status == ACKNOWLEDGE + DRIVER + FEATURES_OK
  Ok(match offset {
    20 => quiet({...transport, offered_page: number})
    32 => quiet(if negotiating { accept(transport, number) } else { transport })
    36 => quiet({...transport, accepted_page: number})
    48 => quiet({...transport, selected: number})
    80 => if active(transport) and number < transport.queues.len() { {transport, event: Notify(number)} } else { quiet(transport) }
    100 => quiet({...transport, interrupt: transport.interrupt.clear_bits(number)})
    112 => change_status(transport, number)
    else => quiet(if configuring { configure(transport, offset, number) } else { transport })
  })
}

pure accept(transport: Transport, number: Int) -> Transport {
  let accepted = match transport.accepted_page {
    0 => low(transport.accepted, number.bit_and(transport.features % PAGE))
    1 => high(transport.accepted, number.bit_and((transport.features + VERSION_1) / PAGE % 2147483648))
    else => transport.accepted
  }
  {...transport, accepted}
}

## Records that the device used buffers.
export pure interrupted(transport: Transport) -> Transport { {...transport, interrupt: transport.interrupt.bit_or(1)} }

## Records that the device configuration changed.
export pure reconfigured(transport: Transport) -> Transport {
  {...transport, interrupt: transport.interrupt.bit_or(2), generation: transport.generation + 1}
}

## Marks a device whose queues the device cannot use.
export pure failed(transport: Transport) -> Transport { {...transport, status: transport.status.bit_or(NEEDS_RESET)} }
