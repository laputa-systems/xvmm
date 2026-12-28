use contracts.errors
use contracts.machine
use devices.block.block
use lifecycle.board
use lifecycle.bus
use memory.guest
use snapshot.store.block as saved_block
use virtio.mmio.transport
use virtio.pci.space
use virtio.queue.ring

pure substitute(data: Bytes, at: Int, part: Bytes) -> Bytes {
  bytes.concat([data[..at], part, data[at + part.len()..]])
}

pure descriptor(address: Int, length: Int, flags: Int, next: Int) -> Result[Bytes] {
  Ok(bytes.concat([bytes.pack_le(address, 8)?, bytes.pack_le(length, 4)?, bytes.pack_le(flags, 2)?, bytes.pack_le(next, 2)?]))
}

tempdir dir {
  let file = dir / "disk"
  file.write(bytes.zero(1024)?)
  let ram = guest.allocate(dir, 16384)?
  defer ram.map.close()
  for read_only in [true, false] {
    let drive = machine.Drive(id: "d", path: file, root: false, read_only:)
    let model = block.open(drive)?
    defer block.close(model)
    let offered = block.features(model)
    let bounds = saved_block.Bounds(ram: ram.ranges, drive:, slots: 2)
    let accepted = 4294967296 + offered
    let queue = ring.Queue(
      size: 4, ready: true, descriptors: 0, driver: 4096, device: 8192,
      next_available: 65535, next_used: 65535, settled: 65535, event_index: true,
    )
    let window = transport.Transport(device_type: block.TYPE, features: offered, queues: [queue], accepted:, status: 15)
    let windows = bus.Windows([window])
    let saved = saved_block.State(queue: bus.queues(windows, 0)[0], accepted: bus.accepted(windows, 0), pending: 1)
    let data = saved_block.encode(saved, bounds)?
    assert data.len() == 44
    assert data[..4] == b"\x01\x03\x01\x00"
    assert data[12..20] == b"\x04\x00\xff\xff\xff\xff\xff\xff"
    let restored = saved_block.decode(data, bounds)?
    assert restored == saved
    assert restored.accepted.bit_and(32) == (if read_only { 32 } else { 0 })
    assert model.drive.read_only == read_only and model.sectors == 2
    if read_only { assert saved_block.decode(data, {...bounds, drive: {...drive, read_only: false}}) is Err(_) }
    let writeback = {...saved, accepted: accepted + 512}
    assert saved_block.encode(writeback, bounds) is Err(_)
    assert saved_block.encode(writeback, {...bounds, drive: {...drive, writeback: true}}) is Ok(_)

    let payload = bytes.concat([b"block", bytes.zero(507)?])
    guest.write(ram, queue.descriptors, bytes.concat([
      descriptor(1024, 16, 1, 1)?, descriptor(2048, 512, 1, 2)?, descriptor(3072, 1, 2, 0)?,
    ]))
    guest.write(ram, 1024, bytes.pack_le(1, 8)?)
    guest.write(ram, 2048, payload)
    guest.write(ram, 3072, b"\xff")
    guest.write(ram, queue.driver, bytes.concat([b"\x00\x00\x03\x00", bytes.zero(12)?]))
    guest.write(ram, queue.device, bytes.zero(40)?)
    let served = block.notify(model, [restored.queue], ram, 0)?
    assert guest.read(ram, 3072, 1)? == (if read_only { b"\x01" } else { b"\x00" })
    assert model.file.read_at(0, 512)? == (if read_only { bytes.zero(512)? } else { payload })
    let wrapped = served.queues[0]
    assert wrapped == {...queue, next_available: 3, next_used: 3, settled: 3}
    let earlier = space.NotifiedQueue(device: 1, queue: 0)
    let pending = board.schedule([earlier], 0, [restored.queue], served.queues)?
    assert pending == [earlier, space.NotifiedQueue(device: 0, queue: 0)]
    let idle = saved_block.State(queue: wrapped, accepted:, pending: null)
    assert saved_block.decode(saved_block.encode(idle, bounds)?, bounds)? == idle
    guest.write(ram, 1024, bytes.pack_le(8, 8)?)
    guest.write(ram, 16, descriptor(2048, 20, 3, 2)?)
    guest.write(ram, queue.driver + 2, bytes.pack_le(4, 2)?)
    guest.write(ram, 3072, b"\xff")
    let identified = block.notify(model, [wrapped], ram, 0)?
    assert identified.queues[0].next_used == 4
    assert guest.read(ram, 3072, 1)? == b"\x00"
    assert guest.read(ram, 2048, 20)? == bytes.concat([b"d", bytes.zero(19)?])
    let partial = saved_block.State(queue: ring.Queue(descriptors: -1), accepted:, pending: null)
    assert saved_block.decode(saved_block.encode(partial, bounds)?, bounds)? == partial
    assert saved_block.encode({...partial, pending: 0}, bounds) is Err(_)
    assert saved_block.encode({...saved, pending: -1}, bounds) is Err(_)
    assert saved_block.encode({...saved, queue: {...queue, settled: 65536}}, bounds) is Err(_)
    for n in range(44) { assert saved_block.decode(data[..n], bounds) is Err(errors.VmmError.Invalid {..}) }
    assert saved_block.decode(bytes.concat([data, b"x"]), bounds) is Err(errors.VmmError.Invalid {..})
    assert saved_block.decode(substitute(data, 0, b"\x02"), bounds) is Err(errors.VmmError.Unsupported {..})
    for bad in [
      substitute(data, 1, b"\x04"), substitute(data, 1, b"\x02"), substitute(data, 1, b"\x01"), substitute(data, 2, b"\x02"),
      substitute(data, 4, bytes.zero(8)?), substitute(data, 11, b"\x80"), substitute(data, 12, b"\x03"),
      substitute(data, 12, b"\x00\x02"), substitute(data, 14, b"\x01"), substitute(data, 18, b"\x00"),
      substitute(data, 20, b"\x01"), substitute(data, 28, b"\x01"), substitute(data, 36, b"\x02"),
      substitute(data, 36, bytes.pack_le(16380, 8)?), substitute(data, 27, b"\x80"),
    ] {
      assert saved_block.decode(bad, bounds) is Err(errors.VmmError.Invalid {..})
    }
  }
}
print "block snapshot controls passed"
