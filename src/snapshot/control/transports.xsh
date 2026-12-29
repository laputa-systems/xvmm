##! Saved transport registers and queue cursors, checked against the opened devices.

use contracts.errors
use contracts.layout
use lifecycle.bus
use memory.guest
use snapshot.state.format
use virtio.mmio.transport
use virtio.pci.space
use virtio.queue.ring

type Windows = {items: List[transport.Transport], pending: List[space.NotifiedQueue]}
type Pci = {items: space.Space, pending: List[space.NotifiedQueue]}

## Validated bus and service order for the next resume.
export type Restored = {connected: bus.Bus, pending: List[space.NotifiedQueue]}

## Captures outstanding service retries in their original order.
export pure save(connected: bus.Bus, pending: List[space.NotifiedQueue]) -> Result[format.Device, Error] {
  match connected {
    bus.Windows(items) => Ok(format.Device(id: "mmio", kind: "mmio-v1", state: bytes.from_text(json.encode(Windows(items:, pending:))?)))
    bus.Pci(items) => Ok(format.Device(id: "pci", kind: "pci-v1", state: bytes.from_text(json.encode(Pci(items:, pending:))?)))
  }
}

## FAILED can be set after activation without resetting the model.
export pure phase(connected: bus.Bus, index: Int) -> Int {
  let status = match connected {
    bus.Windows(items) => items[index].status
    bus.Pci(items) => items.functions[index].status
  }
  status.clear_bits(128)
}

pure word(value: Int) -> Bool { value >= 0 and value <= 4294967295 }
pure half(value: Int) -> Bool { value >= 0 and value <= 65535 }

pure valid_function(item: space.Function, original: space.Function) -> Bool {
  if item.kind != original.kind or item.queue_vectors.len() != original.queue_vectors.len() or item.vectors.len() != original.vectors.len() { return false }
  if item.mapped < layout.MMIO_DEVICES or item.mapped > layout.PCI_CONFIG - 524288 or item.mapped % 524288 != 0 { return false }
  if !half(item.selected) or !half(item.command) or item.line < 0 or item.line > 255 or item.bar % 524288 != 0 { return false }
  for value in [item.bar, item.bar_high, item.indirect_bar, item.indirect_offset, item.indirect_length, item.offered_page, item.accepted_page] {
    if !word(value) { return false }
  }
  for index in [item.config_vector, @item.queue_vectors] {
    if index != 65535 and (index < 0 or index >= item.vectors.len()) { return false }
  }
  for vector in item.vectors {
    if !word(vector.data) or !word(vector.control) { return false }
  }
  item.status >= 0 and item.status <= 255 and item.generation >= 0 and item.generation <= 255
}

pure decode(original: bus.Bus, record: format.Device) -> Result[Restored, Error] {
  let invalid = errors.VmmError.Invalid("snapshot transport")
  if record.state.len() > 131072 { return Err(invalid) }
  let raw = json.decode(record.state.utf8()?)?
  match original {
    bus.Windows(items) => {
      let saved = raw.require_exact(Windows)?
      if saved.items.len() != items.len() { return Err(invalid) }
      for index in range(items.len()) {
        let item = saved.items[index]
        if item.device_type != items[index].device_type or item.features != items[index].features { return Err(invalid) }
        if !word(item.selected) or !word(item.offered_page) or !word(item.accepted_page) or !word(item.generation) { return Err(invalid) }
        if item.interrupt < 0 or item.interrupt > 3 or item.status < 0 or item.status > 255 { return Err(invalid) }
      }
      Ok(Restored(connected: bus.Windows(saved.items), pending: saved.pending))
    }
    bus.Pci(items) => {
      let saved = raw.require_exact(Pci)?
      let functions = saved.items.functions
      if !word(saved.items.address) or functions.len() != items.functions.len() { return Err(invalid) }
      var mapped: List[Int] = []
      for index in range(functions.len()) {
        if !valid_function(functions[index], items.functions[index]) or functions[index].mapped in mapped { return Err(invalid) }
        mapped += [functions[index].mapped]
      }
      Ok(Restored(connected: bus.Pci(saved.items), pending: saved.pending))
    }
  }
}

pure balanced(queue: ring.Queue, retained: Int) -> Bool {
  queue.settled == queue.next_used and queue.next_available == (queue.next_used + retained) % 65536
}

## Validates each ring before reading the guest's available index. No descriptor is
## taken. drives marks the block devices, whose queue the device can disable
## with its cursors still balanced; every other non-ready queue is untouched.
export proc restore(original: bus.Bus, record: format.Device, ram: guest.Memory, drives: List[Bool]) -> Result[Restored, Error] {
  let invalid = errors.VmmError.Invalid("snapshot queues")
  guard let restored = decode(original, record) else { return Err(invalid) }
  let connected = restored.connected
  if save(connected, restored.pending)? != record { return Err(invalid) }
  let features = match original {
    bus.Windows(items) => [item.features for item in items]
    bus.Pci(items) => [item.kind.features for item in items.functions]
  }
  var pending: List[space.NotifiedQueue] = []
  for item in restored.pending {
    if item.device < 0 or item.device >= features.len() or item in pending { return Err(invalid) }
    let queues = bus.queues(connected, item.device)
    if item.queue < 0 or item.queue >= queues.len() or !queues[item.queue].ready or phase(connected, item.device) != 15 { return Err(invalid) }
    pending += [item]
  }
  if drives.len() != features.len() { return Err(invalid) }
  for index in range(features.len()) {
    let queues = bus.queues(connected, index)
    let accepted = bus.accepted(connected, index)
    if accepted < 0 or !word(features[index]) { return Err(invalid) }
    let offered = features[index].bit_or(4294967296)
    if accepted > offered or accepted.bit_and(offered) != accepted { return Err(invalid) }
    let current = phase(connected, index)
    if current not in [0, 1, 3, 11, 15, 79] or (current < 3 and accepted != 0) { return Err(invalid) }
    let started = current == 15 or current == 79
    if queues.len() != bus.queues(original, index).len() { return Err(invalid) }
    for number in range(queues.len()) {
      let queue = queues[number]
      if !half(queue.next_available) or !half(queue.next_used) or !half(queue.settled) or !half(queue.size) { return Err(invalid) }
      if queue.event_index != (started and accepted.bit_and(536870912) != 0) { return Err(invalid) }
      if current < 11 and queue != ring.Queue(size: ring.MAX_SIZE) { return Err(invalid) }
      if queue.next_available != 0 or queue.next_used != 0 or queue.settled != 0 {
        if current != 15 { return Err(invalid) }
        if !queue.ready and (!drives[index] or !balanced(queue, 0)) { return Err(invalid) }
      }
      if !queue.ready { continue }
      if current != 15 { continue }
      if ring.validate(queue, ram.ranges) is Err(_) { return Err(invalid) }
      if !bus.active(connected, index) { continue }
      let available = bytes.unpack_le(guest.read(ram, queue.driver + 2, 2)?, 2)?
      let item = space.NotifiedQueue(device: index, queue: number)
      if available != queue.next_available and item not in pending { pending += [item] }
    }
  }
  Ok(Restored(connected:, pending:))
}
