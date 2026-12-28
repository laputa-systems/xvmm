use contracts.errors
use contracts.machine
use devices.block.block
use memory.guest
use snapshot.store.block as saved_block
use snapshot.store.window
use virtio.mmio.transport
use virtio.queue.ring

pure replace(data: Bytes, at: Int, part: Bytes) -> Bytes {
  bytes.concat([data[..at], part, data[at + part.len()..]])
}

tempdir dir {
  let disk = dir / "disk"
  disk.write(bytes.zero(512)?)
  let ram = guest.allocate(dir, 16384)?
  defer ram.map.close()
  let drive = machine.Drive(id: "d", path: disk, root: false, read_only: false)
  let model = block.open(drive)?
  defer block.close(model)
  let bounds = saved_block.Bounds(ram: ram.ranges, drive:, slots: 1)
  var device = transport.fresh(block.TYPE, block.features(model), 1)
  for pair in [[112, 1], [112, 3], [36, 0], [32, 536870912], [36, 1], [32, 1], [112, 11], [56, 4], [68, 1], [144, 4096], [160, 8192], [20, 1], [48, 0]] {
    device = transport.write(device, pair[0], bytes.pack_le(pair[1], 4)?)?.transport
  }
  device = transport.reconfigured(transport.interrupted(device))
  let suffix = saved_block.State(queue: device.queues[0], accepted: device.accepted, pending: null)
  let decoded = saved_block.decode(saved_block.encode(suffix, bounds)?, bounds)?
  let encoded = window.encode(device, decoded)?
  let restored = window.decode(encoded, decoded, device.device_type, device.features)?
  assert restored == device
  assert !restored.queues[0].event_index
  for offset in [0, 4, 8, 16, 52, 68, 96, 112, 252] {
    assert transport.read(device, b"", offset, 4)? == transport.read(restored, b"", offset, 4)?
  }
  let started = transport.write(restored, 112, bytes.pack_le(15, 4)?)?.transport
  assert started.queues[0].event_index
  let started_suffix = {...decoded, queue: started.queues[0]}
  let started_data = window.encode(started, started_suffix)?
  let started_copy = window.decode(started_data, started_suffix, device.device_type, device.features)?
  assert started_copy == started
  let failed = transport.write(started, 112, bytes.pack_le(128, 4)?)?.transport
  assert window.decode(window.encode(failed, started_suffix)?, started_suffix, failed.device_type, failed.features)? == failed
  let needs_reset = transport.failed(started)
  assert window.decode(window.encode(needs_reset, started_suffix)?, started_suffix, needs_reset.device_type, needs_reset.features)? == needs_reset
  let pending = {...started_suffix, pending: 0}
  assert window.decode(window.encode(failed, pending)?, pending, failed.device_type, failed.features)? == failed
  assert transport.read(started_copy, b"", 112, 4)? == bytes.pack_le(15, 4)?
  assert transport.read(started_copy, b"", 68, 4)? == bytes.pack_le(1, 4)?
  let reset = transport.write(started_copy, 112, bytes.pack_le(0, 4)?)?.transport
  let reset_suffix = saved_block.State(queue: reset.queues[0], accepted: reset.accepted, pending: null)
  let reset_copy = window.decode(window.encode(reset, reset_suffix)?, reset_suffix, reset.device_type, reset.features)?
  assert reset_copy == reset
  assert transport.read(reset_copy, b"", 68, 4)? == bytes.pack_le(0, 4)?
  assert window.encode(device, {...decoded, queue: {...decoded.queue, ready: false}}) is Err(_)
  assert window.encode(device, {...decoded, accepted: 0}) is Err(_)
  assert window.decode(started_data, decoded, device.device_type, device.features) is Err(_)
  for n in range(encoded.len()) { assert window.decode(encoded[..n], decoded, device.device_type, device.features) is Err(_) }
  assert window.decode(bytes.concat([encoded, b"x"]), decoded, device.device_type, device.features) is Err(_)
  assert window.decode(replace(encoded, 0, b"\x02"), decoded, device.device_type, device.features) is Err(errors.VmmError.Unsupported {..})
  assert window.decode(replace(encoded, 2, b"\x04"), decoded, device.device_type, device.features) is Err(_)
  assert window.decode(encoded, decoded, device.device_type, -1) is Err(_)
  assert window.encode({...device, status: -1}, decoded) is Err(errors.VmmError.Invalid {..})
  assert window.encode({...device, accepted: -1}, {...decoded, accepted: -1}) is Err(errors.VmmError.Invalid {..})
  assert window.decode(replace(encoded, 1, b"\x4b"), decoded, device.device_type, device.features) is Err(_)
  let no_event = {...decoded, accepted: 0}
  let no_event_device = {...device, accepted: 0}
  let no_event_data = window.encode(no_event_device, no_event)?
  assert window.decode(no_event_data, {...no_event, pending: 0}, device.device_type, device.features) is Err(_)
  let no_event_started = transport.write(no_event_device, 112, bytes.pack_le(15, 4)?)?.transport
  let no_event_pending = {...no_event, queue: no_event_started.queues[0], pending: 0}
  assert window.decode(window.encode(no_event_started, no_event_pending)?, no_event_pending, device.device_type, device.features)? == no_event_started
  let configuring_failed = transport.write(device, 112, bytes.pack_le(128, 4)?)?.transport
  assert window.decode(window.encode(configuring_failed, decoded)?, decoded, device.device_type, device.features)? == configuring_failed
  let partial_queue = {...decoded.queue, ready: false, descriptors: -1}
  let partial = {...decoded, queue: partial_queue}
  let partial_device = {...device, queues: [partial_queue]}
  assert window.decode(window.encode(partial_device, partial)?, partial, device.device_type, device.features)? == partial_device
  for early_status in [0, 1, 3] {
    let early = {...transport.fresh(block.TYPE, device.features, 1), status: early_status}
    let early_suffix = saved_block.State(queue: early.queues[0], accepted: 0, pending: null)
    assert window.decode(window.encode(early, early_suffix)?, early_suffix, early.device_type, early.features)? == early
    let early_failed = transport.write(early, 112, bytes.pack_le(128, 4)?)?.transport
    assert window.decode(window.encode(early_failed, early_suffix)?, early_suffix, early.device_type, early.features)? == early_failed
    for queue in [
      {...early_suffix.queue, size: 4}, {...early_suffix.queue, descriptors: 16},
      {...early_suffix.queue, driver: 2}, {...early_suffix.queue, device: 4},
    ] {
      assert window.encode({...early, queues: [queue]}, {...early_suffix, queue}) is Err(_)
    }
  }
  for queue in [
    {...decoded.queue, next_available: 1}, {...decoded.queue, next_used: 1}, {...decoded.queue, settled: 1},
  ] {
    assert window.encode({...device, queues: [queue]}, {...decoded, queue}) is Err(_)
  }
  for bad in [2, 4, 7, 12, 16, 32] {
    assert window.decode(replace(encoded, 1, bytes.pack_le(bad, 1)?), decoded, device.device_type, device.features) is Err(_)
  }
}
print "window snapshot controls passed"
