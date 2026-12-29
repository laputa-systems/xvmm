##! Captures a stopped board and restores it from a pair or a pinned native image.

use api.config
use api.http
use api.routes
use contracts.errors
use contracts.layout
use contracts.machine
use devices.block.block
use devices.irq.keyboard
use devices.serial.uart
use host.kvm
use lifecycle.board
use lifecycle.bus
use lifecycle.devices
use memory.guest
use snapshot.control.models
use snapshot.control.transports
use snapshot.state.capture
use snapshot.state.format
use snapshot.store.image
use snapshot.store.memory
use snapshot.store.pair
use virtio.pci.space

## Paths rooted here depend on the current monitor's descriptor table.
export const PROCESS_FDS = p"/proc/self/fd"

pure serial(port: uart.Uart) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.from_ints([port.interrupt_enable, port.line_control, port.modem_control, port.scratch,
    if port.transmit_pending { 1 } else { 0 }])?, bytes.pack_le(port.divisor, 2)?, port.input]))
}

pure restore_serial(data: Bytes) -> Result[uart.Uart, Error] {
  if data.len() < 7 or data.len() > 71 or bytes.unpack_le(data, 1)? > 15 or bytes.unpack_le(data, 1, offset: 4)? > 1 { return Err(errors.VmmError.Invalid("serial snapshot")) }
  Ok(uart.Uart(interrupt_enable: bytes.unpack_le(data, 1)?, line_control: bytes.unpack_le(data, 1, offset: 1)?,
    modem_control: bytes.unpack_le(data, 1, offset: 2)?, scratch: bytes.unpack_le(data, 1, offset: 3)?,
    transmit_pending: bytes.unpack_le(data, 1, offset: 4)? == 1, divisor: bytes.unpack_le(data, 2, offset: 5)?, input: data[7..]))
}

pure is_drive(model: devices.Model) -> Bool {
  match model {
    devices.Block(_) => true
    else => false
  }
}

pure device_count(description: machine.Machine) -> Int {
  description.drives.len() + description.interfaces.len() + (if description.vsock == null { 0 } else { 1 })
}

pure validate(description: machine.Machine) -> Result[Unit, Error] {
  let invalid = errors.VmmError.Invalid("snapshot machine")
  let count = device_count(description)
  if count > layout.LAST_DEVICE_LINE - layout.FIRST_DEVICE_LINE + 1 or description.boot == null { return Err(invalid) }
  if description.boot.kernel.bytes().is_empty() { return Err(invalid) }
  if let socket = description.vsock { if socket.path.bytes().is_empty() { return Err(invalid) } }
  var ids: List[Str] = []
  for drive in description.drives {
    if drive.root and !ids.is_empty() { return Err(invalid) }
    if let uuid = drive.partuuid { if uuid.byte_len() > http.MAX_BODY { return Err(invalid) } }
    if drive.id.byte_len() > http.MAX_BODY or drive.id in ids { return Err(invalid) }
    ids += [config.check_id(drive.id)?]
  }
  ids = []
  for interface in description.interfaces {
    let name = bytes.from_text(interface.tap)
    if name.is_empty() or name.len() >= 16 or name.find(b"\x00") != null or name.find(b"%") != null { return Err(invalid) }
    if let mac = interface.mac { if mac.len() != 6 { return Err(invalid) } }
    if interface.id.byte_len() > http.MAX_BODY or interface.id in ids { return Err(invalid) }
    ids += [config.check_id(interface.id)?]
  }
  Ok(())
}

## A legacy pair reopens the configured name in a different process.
export pure process_local(path: Path) -> Bool {
  for name in [path, path.normalize()] {
    for prefix in [p"/dev/fd", p"/dev/stdin", p"/dev/stdout", p"/dev/stderr", p"/proc/self", p"/proc/thread-self"] {
      if name.starts_with(prefix) { return true }
    }
    if name.starts_with(p"/proc") {
      let parts = name.components()
      if parts.len() >= 3 and rx"^[0-9]+$".matches(parts[2].display()) { return true }
      if parts.len() >= 4 and parts[3] in [p"fd", p"root", p"cwd", p"exe"] { return true }
    }
  }
  false
}

## Writes both files. The board stays paused and unchanged.
export proc create(paused: board.Board, files: routes.SnapshotFiles) -> Result[board.Board, Error] {
  if let socket = paused.machine.vsock {
    if process_local(socket.path) { return Err(errors.VmmError.Unsupported("legacy snapshot needs a persistent vsock path")) }
  }
  for slot in paused.slots {
    if let devices.Block(device) = slot.model {
      if device.backing == block.Anonymous or process_local(device.drive.path) {
        return Err(errors.VmmError.Unsupported("legacy snapshot needs persistent drive paths"))
      }
    }
  }
  let saved = save(paused, memory.fingerprint(paused.ram)?)?
  pair.write(paused, files, format.encode(saved)?)?
  Ok(paused)
}

## Both storage formats bind the same device encodings to the full RAM digest.
export proc save(paused: board.Board, digest: Str) -> Result[format.State, Error] {
  validate(paused.machine)?
  let transport = transports.save(paused.bus, paused.pending)?
  let original = bus.fresh([slot.model for slot in paused.slots], paused.machine.pci)?
  let _ = transports.restore(original, transport, paused.ram, [is_drive(slot.model) for slot in paused.slots])?
  var records = [
    format.Device(id: "uart", kind: "uart-v1", state: serial(paused.uart)?),
    format.Device(id: "keyboard", kind: "keyboard-v1", state: paused.keyboard.output),
    transport,
  ]
  for index in range(paused.slots.len()) {
    let slot = paused.slots[index]
    if let devices.Vsock(socket) = slot.model {
      if socket.event_ack { models.require_event(bus.queues(paused.bus, index)[2], paused.ram, transports.phase(paused.bus, index) == 15)? }
    }
    records += [format.Device(id: slot.id, kind: models.kind(slot.model), state: models.encode(slot.model)?)]
  }
  Ok(format.State(machine: paused.machine, processors: capture.processors(paused.vm)?, platform: capture.platform(paused.vm)?,
    devices: records, memory_digest: digest))
}

## Builds a paused board from both files, without reloading boot images.
export proc load(files: routes.LoadFiles) -> Result[board.Board, Error] {
  let state = pair.state(files.state)?
  restore(Legacy({...state, machine: {...state.machine, track_dirty_pages: files.track_dirty_pages}}, files.memory))
}

## Memory and storage grants for the two distinct publication contracts.
export enum Source { Legacy(format.State, Path), Embedded(image.Image, Path) }

## Validates record order and versions without opening a VM or device.
export pure check(state: format.State) -> Result[uart.Uart, Error] {
  format.require_layout(state)?
  let description = state.machine
  validate(description)?
  let invalid = errors.VmmError.Invalid("snapshot device records")
  guard let digest = state.memory_digest else { return Err(errors.VmmError.Invalid("missing memory digest")) }
  if !rx"^[a-f0-9]{64}$".matches(digest) { return Err(errors.VmmError.Invalid("memory digest")) }
  let records = state.devices
  let count = device_count(description)
  if records.len() != count + 3 { return Err(invalid) }
  format.require_record(records[0], "uart", "uart-v1")?
  format.require_record(records[1], "keyboard", "keyboard-v1")?
  if !records[1].state.is_empty() { return Err(invalid) }
  let transport = if description.pci { "pci" } else { "mmio" }
  format.require_record(records[2], transport, f"{transport}-v1")?
  for index in range(description.drives.len()) {
    format.require_record(records[3 + index], description.drives[index].id, models.BLOCK)?
  }
  for index in range(description.interfaces.len()) {
    format.require_record(records[3 + description.drives.len() + index], description.interfaces[index].id, models.NET)?
  }
  if description.vsock != null { format.require_record(records[-1], "vsock", models.VSOCK)? }
  restore_serial(records[0].state)
}

## Host compatibility precedes private RAM allocation and device acquisition.
export proc restore(source: Source) -> Result[board.Board, Error] {
  let state = match source { Legacy(saved, _) => saved, Embedded(saved, _) => saved.state }
  let port = check(state)?
  let records = state.devices
  var description = state.machine
  let count = device_count(description)
  guard let digest = state.memory_digest else { return Err(errors.VmmError.Invalid("missing memory digest")) }
  var vm = kvm.create()?
  var held: guest.Memory? = null
  var opened: List[devices.Opened] = []
  let attempt = try {
    for _ in range(description.vcpus) { vm = kvm.add_vcpu(vm)? }
    capture.require_compatible(vm, state)?
    let ram = match source {
      Legacy(_, path) => {
        memory.verify(path, description.memory, digest)?
        memory.restore(p"/dev/shm", path, description.memory)?
      }
      Embedded(saved, _) => memory.private_copy(p"/dev/shm", saved.file, description.memory, saved.start)?
    }
    held = ram
    if memory.fingerprint(ram)? != digest { Err(errors.VmmError.Invalid("changed snapshot memory"))? }
    let opening = match source {
      Legacy(_, _) => devices.open_all(description)
      Embedded(saved, dir) => {
        var copies: List[machine.Drive] = []
        var offset = saved.start + description.memory
        for index in range(description.drives.len()) {
          let size = bytes.unpack_le(records[index + 3].state, 8)?
          let device = image.disk(saved, dir, description.drives[index], offset, size)?
          opened += [devices.Opened(id: device.drive.id, model: devices.Block(device))]
          copies += [device.drive]
          offset += size
        }
        description = {...description, drives: copies}
        if let socket = description.vsock {
          description = {...description, vsock: {...socket, path: dir / f".vsock-{random.secure_bytes(16)?.hex()}"}}
        }
        devices.open_all({...description, drives: []})
      }
    }
    opened += opening.opened
    if let problem = opening.failure { Err(problem)? }
    let original = bus.fresh([slot.model for slot in opened], description.pci)?
    let restored = transports.restore(original, records[2], ram, [is_drive(slot.model) for slot in opened])?
    var pending = restored.pending
    var connected = restored.connected
    var interrupts: List[Int] = []
    var slots: List[board.Slot] = []
    for index in range(opened.len()) {
      let slot = opened[index]
      let record = records[index + 3]
      let activated = transports.phase(connected, index) == 15
      let queues = bus.queues(connected, index)
      var model = models.restore(slot.model, record.state, queues, ram.ranges, bus.accepted(connected, index), activated)?
      if let devices.Vsock(socket) = model {
        # Only a guest kick may acknowledge the reset after publication.
        let event = space.NotifiedQueue(device: index, queue: 2)
        pending = [item for item in pending if item != event]
        if socket.event_ack {
          models.require_event(queues[2], ram, activated)?
          interrupts = [2]
        } else if socket.reset_event and bus.active(connected, index) and queues[2].ready {
          let available = bytes.unpack_le(guest.read(ram, queues[2].driver + 2, 2)?, 2)?
          if available != queues[2].next_available {
            let done = devices.notify(model, queues, ram, 2)?
            model = done.model
            connected = bus.with_queues(connected, index, done.queues)
            interrupts = done.interrupts
          }
        }
      }
      slots += [board.Slot(id: slot.id, model:)]
    }
    capture.restore(vm, state)?
    for index in range(ram.ranges.len()) {
      let region = ram.ranges[index]
      kvm.map_memory(vm, index, region.start, ram.map, region.offset, region.length, log_dirty: description.track_dirty_pages)?
    }
    if !interrupts.is_empty() { connected = bus.interrupt(connected, vm, count - 1, interrupts)? }
    board.Board(machine: description, vm:, ram:, uart: port, keyboard: keyboard.Keyboard(), slots:, bus: connected, pending:)
  }
  if let Err(problem) = attempt {
    var cleanup: List[Error] = []
    if let Err(failure) = kvm.destroy(vm) { cleanup += [failure] }
    for slot in opened {
      if let Err(failure) = devices.close(slot.model) { cleanup += [failure] }
    }
    if let ram = held {
      if let Err(failure) = guest.release(ram) { cleanup += [failure] }
    }
    if !cleanup.is_empty() { return Err(errors.VmmError.Host(errors.combined(problem, cleanup)), cause: problem) }
  }
  attempt
}
