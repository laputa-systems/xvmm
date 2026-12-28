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
  for bad in [2, 4, 7, 12, 16, 32] {
    assert window.decode(replace(encoded, 1, bytes.pack_le(bad, 1)?), decoded, device.device_type, device.features) is Err(_)
  }
}
print "window snapshot controls passed"
