##! The PCI bus with one virtio function per device: configuration space through
##! the ports 0xcf8 and 0xcfc and through the window at layout.PCI_CONFIG, the
##! BARs and the MSI-X tables.

use contracts.errors
use contracts.layout
use virtio.queue.ring

## What a device offers. features excludes VIRTIO_F_VERSION_1.
export type Kind = {device_type: Int, features: Int, queue_count: Int}

## One function. accepted is the feature mask chosen by the driver.
export type Function = {
  kind: Kind,
  queues: List[ring.Queue],
  accepted: Int = 0,
  command: Int = 0,
  bar: Int = 0,
  bar_high: Int = 0,
  mapped: Int = 0,
  line: Int = 0,
  status: Int = 0,
  offered_page: Int = 0,
  accepted_page: Int = 0,
  selected: Int = 0,
  config_vector: Int = 65535,
  queue_vectors: List[Int] = [],
  vectors: List[Vector] = [],
  control_enabled: Bool = true,
  control_masked: Bool = false,
  enabled: Bool = false,
  masked: Bool = true,
  generation: Int = 0,
  indirect_bar: Int = 0,
  indirect_offset: Int = 0,
  indirect_length: Int = 0,
}

## One MSI-X vector and its pending interrupt.
export type Vector = {address: Int = 0, data: Int = 0, control: Int = 1, pending: Bool = false}

## The bus. Device N of the machine is function N.
export type Space = {functions: List[Function], address: Int = 0}

## Whether the driver has started this function and it still accepts work.
export pure active(space: Space, device: Int) -> Bool { space.functions[device].status.bit_and(196) == 4 }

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
export pure fresh(kinds: List[Kind]) -> Result[Space, Error] {
  if kinds.len() > 31 { return Err(errors.VmmError.Invalid("too many PCI functions")) }
  for kind in kinds {
    if kind.queue_count < 0 or kind.queue_count > 2047 { return Err(errors.VmmError.Invalid("too many PCI queues")) }
  }
  Ok(Space(functions: [new_function(kinds[index], 3221749760 + index * 524288) for index in range(kinds.len())]))
}

pure new_function(kind: Kind, bar: Int) -> Function {
  Function(kind:, bar:, mapped: bar, queues: [ring.Queue(size: ring.MAX_SIZE) for _ in range(kind.queue_count)],
    queue_vectors: [65535 for _ in range(kind.queue_count)], vectors: [Vector() for _ in range(kind.queue_count + 1)])
}

pure replace(space: Space, device: Int, function: Function) -> Space {
  {...space, functions: [if index == device { function } else { space.functions[index] } for index in range(space.functions.len())]}
}

pure quiet(space: Space) -> Written { Written(space:, event: Nothing, messages: []) }

pure cap(next: Int, kind: Int, offset: Int, length: Int, size: Int = 16) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_le(9, 1)?, bytes.pack_le(next, 1)?, bytes.pack_le(size, 1)?, bytes.pack_le(kind, 1)?, bytes.zero(4)?, bytes.pack_le(offset, 4)?, bytes.pack_le(length, 4)?]))
}

pure config(function: Function?) -> Result[Bytes, Error] {
  if function == null { return Ok(bytes.concat([bytes.pack_le(223838342, 4)?, bytes.zero(4)?, bytes.pack_le(100663296, 4)?, bytes.zero(4084)?])) }
  let item = function
  let id = 4160 + item.kind.device_type
  let class = if item.kind.device_type == 2 { 25165824 } else if item.kind.device_type == 1 { 33554432 } else { 16711680 }
  let control = item.kind.queue_count + (if item.control_enabled { 32768 } else { 0 }) + (if item.control_masked { 16384 } else { 0 })
  let prefix = bytes.concat([
    bytes.pack_le(6900 + id * 65536, 4)?, bytes.pack_le(1048576 + item.command, 4)?, bytes.pack_le(class + 1, 4)?, bytes.zero(4)?,
    bytes.pack_le(item.bar + 4, 4)?, bytes.pack_le(item.bar_high, 4)?, bytes.zero(20)?,
    bytes.pack_le(6900 + id * 65536, 4)?, bytes.zero(4)?, bytes.pack_le(64, 4)?, bytes.zero(4)?, bytes.pack_le(item.line, 4)?,
    cap(80, 1, 0, 56)?, cap(96, 3, 8192, 1)?, cap(112, 4, 16384, 4096)?, cap(132, 2, 24576, 4096, size: 20)?,
    bytes.pack_le(4, 4)?, bytes.pack_le(9, 1)?, bytes.pack_le(152, 1)?, bytes.pack_le(20, 1)?, bytes.pack_le(5, 1)?,
    bytes.pack_le(item.indirect_bar, 4)?, bytes.pack_le(item.indirect_offset, 4)?, bytes.pack_le(item.indirect_length, 4)?, bytes.zero(4)?,
    bytes.pack_le(17, 1)?, bytes.zero(1)?,
    bytes.pack_le(control, 2)?, bytes.pack_le(32768, 4)?, bytes.pack_le(294912, 4)?,
  ])
  Ok(bytes.concat([prefix, bytes.zero(4096 - prefix.len())?]))
}

pure slot(space: Space, address: Int) -> Int? {
  let relative = address - layout.PCI_CONFIG
  if relative < 0 or relative >= 1048576 { return null }
  let number = relative / 32768
  if relative % 32768 >= 4096 or number > space.functions.len() { return null }
  number
}

pure config_read(space: Space, configurations: List[Bytes], address: Int, width: Int) -> Result[Reading, Error] {
  if address % 4 + width > 4 { return Ok(Reading(space:, value: bytes.concat([bytes.pack_le(4294967295, 4)?, bytes.pack_le(4294967295, 4)?])[..width])) }
  guard let number = slot(space, address) else { return Ok(Reading(space:, value: bytes.concat([bytes.pack_le(4294967295, 4)?, bytes.pack_le(4294967295, 4)?])[..width])) }
  let data = config(if number == 0 { null } else { space.functions[number - 1] })?
  let offset = (address - layout.PCI_CONFIG) % 4096
  if offset + width > data.len() { return Ok(Reading(space:, value: bytes.zero(width)?)) }
  if number != 0 and offset >= 148 and offset < 152 {
    let function = space.functions[number - 1]
    let length = function.indirect_length
    if !indirect_valid(function) { return Ok(Reading(space:, value: bytes.zero(width)?)) }
    let done = bar_read(space, configurations, number - 1, function.indirect_offset, length)?
    let data = bytes.concat([done.value, bytes.zero(4 - length)?])
    let start = offset - 148
    return Ok(Reading(space: done.space, value: data[start..start + width]))
  }
  Ok(Reading(space:, value: data[offset..offset + width]))
}

pure indirect_valid(function: Function) -> Bool {
  let length = function.indirect_length
  function.indirect_bar.bit_and(255) == 0 and length in [1, 2, 4] and function.indirect_offset <= 524288 - length
}

pure partial(before: Int, register: Int, offset: Int, data: Bytes) -> Result[Int, Error] {
  let start = offset - register
  let original = bytes.pack_le(before, 4)?
  bytes.unpack_le(bytes.concat([original[..start], data, original[start + data.len()..]]), 4)
}

pure flush(function: Function) -> RaisedFunction {
  var messages: List[Message] = []
  var vectors: List[Vector] = []
  for vector in function.vectors {
    if vector.pending and function.enabled and !function.masked and vector.control.bit_and(1) == 0 {
      messages += [Message(address: vector.address, data: vector.data)]
      vectors += [{...vector, pending: false}]
    } else { vectors += [vector] }
  }
  RaisedFunction(function: {...function, vectors}, messages:)
}

type RaisedFunction = {function: Function, messages: List[Message]}

pure config_write(space: Space, address: Int, data: Bytes) -> Result[Written, Error] {
  if data.len() not in [1, 2, 4] { return Ok(quiet(space)) }
  if address % 4 + data.len() > 4 { return Ok(quiet(space)) }
  guard let number = slot(space, address) else { return Ok(quiet(space)) }
  if number == 0 { return Ok(quiet(space)) }
  let index = number - 1
  let old = space.functions[index]
  let offset = (address - layout.PCI_CONFIG) % 4096
  let value = bytes.unpack_le(data, data.len())?
  if offset >= 148 and offset < 152 {
    if !indirect_valid(old) { return Ok(quiet(space)) }
    let length = if old.indirect_length < data.len() { old.indirect_length } else { data.len() }
    return bar_write(space, index, old.indirect_offset, data[..length])
  }
  var changed = old
  if (offset >= 4 and offset + data.len() <= 6) or (offset == 4 and data.len() == 4) {
    changed = {...old, command: partial(old.command, 4, offset, data)?.bit_and(65535)}
    if old.command.bit_and(2) == 0 and changed.command.bit_and(2) != 0 {
      var available = changed.bar_high == 0 and changed.bar >= layout.MMIO_DEVICES and changed.bar <= layout.PCI_CONFIG - 524288
      for other in range(space.functions.len()) {
        if other != index and space.functions[other].mapped == changed.bar { available = false }
      }
      if available { changed = {...changed, mapped: changed.bar} }
    }
  } else if offset >= 16 and offset + data.len() <= 20 {
    changed = {...old, bar: partial(old.bar, 16, offset, data)?.bit_and(4294443008)}
  } else if offset >= 20 and offset + data.len() <= 24 {
    changed = {...old, bar_high: partial(old.bar_high, 20, offset, data)?}
  } else if offset == 60 and data.len() == 1 {
    changed = {...old, line: value}
  } else if offset >= 136 and offset + data.len() <= 140 {
    changed = {...old, indirect_bar: partial(old.indirect_bar, 136, offset, data)?}
  } else if offset >= 140 and offset + data.len() <= 144 {
    changed = {...old, indirect_offset: partial(old.indirect_offset, 140, offset, data)?}
  } else if offset >= 144 and offset + data.len() <= 148 {
    changed = {...old, indirect_length: partial(old.indirect_length, 144, offset, data)?}
  } else if (offset == 154 and data.len() == 2) or (offset == 152 and data.len() == 4) {
    let control = if data.len() == 4 { value / 65536 } else { value }
    changed = {...old, control_enabled: control.bit_and(32768) != 0, control_masked: control.bit_and(16384) != 0,
      enabled: control.bit_and(32768) != 0, masked: control.bit_and(16384) != 0}
  }
  let delivered = flush(changed)
  Ok(Written(space: replace(space, index, delivered.function), event: Nothing, messages: delivered.messages))
}

pure port_address(space: Space, port: Int) -> Int {
  let selected = space.address
  layout.PCI_CONFIG + (selected / 65536 % 256) * 1048576 + (selected / 2048 % 32) * 32768 + (selected / 256 % 8) * 4096 + selected.bit_and(252) + port - 3324
}

pure low(before: Int, value: Int) -> Int {
  let previous = ((before % 4294967296) + 4294967296) % 4294967296
  before - previous + value
}

pure high(before: Int, value: Int) -> Int {
  let previous = ((before % 4294967296) + 4294967296) % 4294967296
  let signed = if value >= 2147483648 { value - 4294967296 } else { value }
  signed * 4294967296 + previous
}

pure upper(value: Int) -> Int {
  let adjust = if value < 0 and value % 4294967296 != 0 { 1 } else { 0 }
  (value / 4294967296 + 4294967296 - adjust) % 4294967296
}

pure common_read(function: Function, offset: Int, width: Int) -> Result[Bytes, Error] {
  let present = function.selected < function.queues.len()
  let queue = if present { function.queues[function.selected] } else { ring.Queue() }
  let value = match offset {
    0 => if width == 4 { function.offered_page } else { 0 }
    4 => if width != 4 { 0 } else if function.offered_page == 0 { function.kind.features % 4294967296 } else if function.offered_page == 1 { function.kind.features / 4294967296 + 1 } else { 0 }
    8 => if width == 4 { function.accepted_page } else { 0 }
    16 => if width == 2 { function.config_vector } else { 0 }
    18 => if width == 2 { function.queues.len() } else { 0 }
    20 => if width == 1 { function.status } else { 0 }
    21 => if width == 1 { function.generation } else { 0 }
    22 => if width == 2 { function.selected } else { 0 }
    24 => if width == 2 { queue.size } else { 0 }
    26 => if width != 2 { 0 } else if present { function.queue_vectors[function.selected] } else { 65535 }
    28 => if width == 2 and queue.ready { 1 } else { 0 }
    30 => if width == 2 { function.selected } else { 0 }
    32 => if width == 4 { ((queue.descriptors % 4294967296) + 4294967296) % 4294967296 } else { 0 }
    36 => if width == 4 { upper(queue.descriptors) } else { 0 }
    40 => if width == 4 { ((queue.driver % 4294967296) + 4294967296) % 4294967296 } else { 0 }
    44 => if width == 4 { upper(queue.driver) } else { 0 }
    48 => if width == 4 { ((queue.device % 4294967296) + 4294967296) % 4294967296 } else { 0 }
    52 => if width == 4 { upper(queue.device) } else { 0 }
    else => 0
  }
  bytes.pack_le(value, width)
}

pure common_write(space: Space, device: Int, offset: Int, data: Bytes) -> Result[Written, Error] {
  if data.len() not in [1, 2, 4] { return Ok(quiet(space)) }
  let function = space.functions[device]
  let value = bytes.unpack_le(data, data.len())?
  let width = data.len()
  var changed = function
  var event = Nothing
  if offset == 20 and width == 1 {
    if value == 0 {
      let reset_device = function.status.bit_and(196) != 0
      let fresh = new_function(function.kind, function.bar)
      changed = {...fresh, command: function.command, bar_high: function.bar_high, mapped: function.mapped, line: function.line,
        indirect_bar: function.indirect_bar, indirect_offset: function.indirect_offset, indirect_length: function.indirect_length}
      if reset_device {
        changed = {...changed, control_enabled: false}
        event = Reset(device)
      } else {
        changed = {...changed, vectors: function.vectors, control_enabled: function.control_enabled, control_masked: function.control_masked,
          enabled: function.enabled, masked: function.masked}
      }
    } else if value.bit_and(128) != 0 {
      changed = {...function, status: function.status.bit_or(128)}
    } else if (function.status == 0 and value == 1) or (function.status == 1 and value == 3) or (function.status == 3 and value == 11) or (function.status == 11 and value == 15) {
      changed = {...function, status: value}
      if value == 15 {
        changed = {...changed, queues: [{...queue, event_index: function.accepted.bit_and(536870912) != 0} for queue in function.queues]}
        event = Activate(device)
      }
    }
  } else if offset == 0 and width == 4 { changed = {...function, offered_page: value}
  } else if offset == 8 and width == 4 { changed = {...function, accepted_page: value}
  } else if offset == 12 and width == 4 and function.status == 3 {
    if function.accepted_page == 0 { changed = {...function, accepted: low(function.accepted, value.bit_and(function.kind.features % 4294967296))}
    } else if function.accepted_page == 1 { changed = {...function, accepted: high(function.accepted, value.bit_and(function.kind.features / 4294967296 + 1))} }
  } else if offset == 16 and width == 2 { changed = {...function, config_vector: if value < function.vectors.len() { value } else { 65535 }}
  } else if offset == 22 and width == 2 { changed = {...function, selected: value}
  } else if offset == 26 and width == 2 and function.selected < function.queues.len() {
    changed = {...function, queue_vectors: [if index == function.selected { if value < function.vectors.len() { value } else { 65535 } } else { function.queue_vectors[index] } for index in range(function.queue_vectors.len())]}
  } else if function.status == 11 and function.selected < function.queues.len() {
    let queue = function.queues[function.selected]
    let next = match offset {
      24 => if width == 2 { {...queue, size: value} } else { queue }
      28 => if width == 2 and value != 0 { {...queue, ready: value == 1} } else { queue }
      32 => if width == 4 { {...queue, descriptors: low(queue.descriptors, value)} } else { queue }
      36 => if width == 4 { {...queue, descriptors: high(queue.descriptors, value)} } else { queue }
      40 => if width == 4 { {...queue, driver: low(queue.driver, value)} } else { queue }
      44 => if width == 4 { {...queue, driver: high(queue.driver, value)} } else { queue }
      48 => if width == 4 { {...queue, device: low(queue.device, value)} } else { queue }
      52 => if width == 4 { {...queue, device: high(queue.device, value)} } else { queue }
      else => queue
    }
    changed = {...function, queues: [if index == function.selected { next } else { function.queues[index] } for index in range(function.queues.len())]}
  }
  Ok(Written(space: replace(space, device, changed), event:, messages: []))
}

pure bar_device(space: Space, address: Int) -> Int? {
  for index in range(space.functions.len()) {
    let function = space.functions[index]
    if function.command.bit_and(2) != 0 and address >= function.mapped and address - function.mapped < 524288 { return index }
  }
  null
}

## Reads an address outside RAM. configurations holds the configuration space of
## each device. Addresses of nothing read zeros.
export pure read(space: Space, configurations: List[Bytes], address: Int, width: Int) -> Result[Reading, Error] {
  if address >= layout.PCI_CONFIG and address < layout.PCI_CONFIG + layout.PCI_CONFIG_SIZE { return config_read(space, configurations, address, width) }
  guard let device = bar_device(space, address) else { return Ok(Reading(space:, value: bytes.zero(width)?)) }
  bar_read(space, configurations, device, address - space.functions[device].mapped, width)
}

pure bar_read(space: Space, configurations: List[Bytes], device: Int, offset: Int, width: Int) -> Result[Reading, Error] {
  let function = space.functions[device]
  if offset < 56 { return Ok(Reading(space:, value: common_read(function, offset, width)?)) }
  if offset >= 16384 and offset < 20480 {
    let data = configurations[device]
    let start = offset - 16384
    if start >= data.len() { return Ok(Reading(space:, value: bytes.zero(width)?)) }
    let end = if start + width < data.len() { start + width } else { data.len() }
    return Ok(Reading(space:, value: bytes.concat([data[start..end], bytes.zero(width - end + start)?])))
  }
  if offset >= 32768 and offset < 294912 {
    let entry = (offset - 32768) / 16
    if entry < function.vectors.len() and width in [4, 8] {
      let vector = function.vectors[entry]
      let position = (offset - 32768) % 16
      if width == 8 and position == 0 { return Ok(Reading(space:, value: bytes.pack_signed(vector.address, 8, "little")?)) }
      if width == 8 and position == 8 { return Ok(Reading(space:, value: bytes.concat([bytes.pack_le(vector.data, 4)?, bytes.pack_le(vector.control, 4)?]))) }
      if width == 4 and position in [0, 4, 8, 12] {
        let value = match position {
          0 => ((vector.address % 4294967296) + 4294967296) % 4294967296
          4 => upper(vector.address)
          8 => vector.data
          else => vector.control
        }
        return Ok(Reading(space:, value: bytes.pack_le(value, width)?))
      }
    }
    return Ok(Reading(space:, value: bytes.concat([bytes.pack_le(4294967295, 4)?, bytes.pack_le(4294967295, 4)?])[..width]))
  }
  if offset >= 294912 and offset + width <= 296960 {
    let start = offset - 294912
    var octets: List[Bytes] = []
    for byte_index in range(width) {
      var value = 0
      var bit = 1
      for bit_index in range(8) {
        let index = (start + byte_index) * 8 + bit_index
        if index < function.vectors.len() and function.vectors[index].pending { value += bit }
        bit *= 2
      }
      octets += [bytes.pack_le(value, 1)?]
    }
    return Ok(Reading(space:, value: bytes.concat(octets)))
  }
  Ok(Reading(space:, value: bytes.zero(width)?))
}

## Writes an address outside RAM. A device that starts gets its queues with
## event_index set when the driver accepted VIRTIO_F_EVENT_IDX.
export pure write(space: Space, address: Int, data: Bytes) -> Result[Written, Error] {
  if address >= layout.PCI_CONFIG and address < layout.PCI_CONFIG + layout.PCI_CONFIG_SIZE { return config_write(space, address, data) }
  guard let device = bar_device(space, address) else { return Ok(quiet(space)) }
  bar_write(space, device, address - space.functions[device].mapped, data)
}

pure bar_write(space: Space, device: Int, offset: Int, data: Bytes) -> Result[Written, Error] {
  let function = space.functions[device]
  if offset < 56 { return common_write(space, device, offset, data) }
  if offset >= 24576 and offset < 28672 and (offset - 24576) % 4 == 0 and data.len() in [2, 4] {
    let queue = (offset - 24576) / 4
    if active(space, device) and queue < function.queues.len() { return Ok(Written(space:, event: Notify(NotifiedQueue(device:, queue:)), messages: [])) }
    return Ok(quiet(space))
  }
  if offset >= 32768 and offset < 294912 and data.len() in [4, 8] {
    let index = (offset - 32768) / 16
    if index >= function.vectors.len() { return Ok(quiet(space)) }
    let value = bytes.unpack_le(data, 4)?
    let vector = function.vectors[index]
    let position = (offset - 32768) % 16
    let second = if data.len() == 8 { bytes.unpack_le(data, 4, offset: 4)? } else { 0 }
    let changed = match position {
      0 => {...vector, address: if data.len() == 8 { high(low(vector.address, value), second) } else { low(vector.address, value) }}
      4 => if data.len() == 4 { {...vector, address: high(vector.address, value)} } else { vector }
      8 => {...vector, data: value, control: if data.len() == 8 { second } else { vector.control }}
      12 => if data.len() == 4 { {...vector, control: value} } else { vector }
      else => vector
    }
    let updated = {...function, vectors: [if at == index { changed } else { function.vectors[at] } for at in range(function.vectors.len())]}
    let delivered = flush(updated)
    return Ok(Written(space: replace(space, device, delivered.function), event: Nothing, messages: delivered.messages))
  }
  Ok(quiet(space))
}

## Whether the bus answers a port: 0xcf8 to 0xcff.
export pure owns_port(port: Int) -> Bool { port >= 3320 and port < 3328 }

## Indirect BAR reads through PCI_CFG have the same device data and side effects as MMIO.
export pure read_port(space: Space, configurations: List[Bytes], port: Int, width: Int) -> Result[Reading, Error] {
  if port >= 3320 and port + width <= 3324 { return Ok(Reading(space:, value: bytes.pack_le(space.address, 4)?[port - 3320..port - 3320 + width])) }
  if port >= 3324 and port + width <= 3328 and space.address.bit_and(2147483648) != 0 { return read(space, configurations, port_address(space, port), width) }
  Ok(Reading(space:, value: bytes.concat([bytes.pack_le(4294967295, 4)?, bytes.pack_le(4294967295, 4)?])[..width]))
}

## Writes a port of owns_port.
export pure write_port(space: Space, port: Int, data: Bytes) -> Result[Written, Error] {
  if port >= 3320 and port + data.len() <= 3324 { return Ok(quiet({...space, address: partial(space.address, 3320, port, data)?})) }
  if port >= 3324 and port + data.len() <= 3328 and space.address.bit_and(2147483648) != 0 { return config_write(space, port_address(space, port), data) }
  Ok(quiet(space))
}

## The bus after a device served its queues.
export pure with_queues(space: Space, device: Int, queues: List[ring.Queue]) -> Space { replace(space, device, {...space.functions[device], queues}) }

## Marks a device whose queues it cannot use.
export pure failed(space: Space, device: Int) -> Space { replace(space, device, {...space.functions[device], status: space.functions[device].status.bit_or(64)}) }

pure raise(space: Space, device: Int, indexes: List[Int]) -> Raised {
  let function = space.functions[device]
  let marked = {...function, vectors: [if index in indexes { {...function.vectors[index], pending: true} } else { function.vectors[index] } for index in range(function.vectors.len())]}
  let delivered = flush(marked)
  Raised(space: replace(space, device, delivered.function), messages: delivered.messages)
}

## Records that a device used buffers of the queues.
export pure interrupted(space: Space, device: Int, queues: List[Int]) -> Result[Raised, Error] {
  let function = space.functions[device]
  Ok(raise(space, device, [function.queue_vectors[index] for index in queues if index >= 0 and index < function.queue_vectors.len()]))
}

## Records that the configuration of a device changed.
export pure reconfigured(space: Space, device: Int) -> Result[Raised, Error] {
  let function = space.functions[device]
  let updated = replace(space, device, {...function, generation: (function.generation + 1) % 256})
  Ok(raise(updated, device, [function.config_vector]))
}
