use contracts.errors
use memory.guest
use virtio.queue.ring

let end = 4096
let ram = guest.ranges(end)
for event in [false, true] {
  let queue = ring.Queue(size: 16, descriptors: 0, driver: 256, device: 512, ready: true, event_index: event)
  assert ring.validate({...queue, driver: end - 38}, ram) is Ok(_)
  assert ring.validate({...queue, driver: end - 36}, ram) is Err(errors.VmmError.Guest {..})
  assert ring.validate({...queue, device: end - 136}, ram) is Ok(_)
  assert ring.validate({...queue, device: end - 132}, ram) is Err(errors.VmmError.Guest {..})
}

# A batch of finished requests publishes every entry before one index move, even
# when the used ring wraps. A batch with an invalid entry changes nothing.
tempdir dir {
  let memory = guest.allocate(dir, end)?
  defer memory.map.close()?
  let first = ring.Chain(head: 0, buffers: [ring.Buffer(address: 1024, length: 16, writable: true)], terminated: true)
  let second = ring.Chain(head: 1, buffers: [ring.Buffer(address: 2048, length: 8, writable: true)], terminated: true)
  let queue = ring.Queue(size: 16, descriptors: 0, driver: 256, device: 512, ready: true, next_used: 65535)
  let done = ring.finish_all(queue, memory, [ring.Completed(chain: first, written: 5), ring.Completed(chain: second, written: 7)])?
  assert done.next_used == 1 and bytes.unpack_le(guest.read(memory, 514, 2)?, 2)? == 1
  assert guest.read(memory, 512 + 4 + 8 * 15, 8)? == bytes.concat([bytes.pack_le(0, 4)?, bytes.pack_le(5, 4)?])
  assert guest.read(memory, 512 + 4, 8)? == bytes.concat([bytes.pack_le(1, 4)?, bytes.pack_le(7, 4)?])
  let bad = ring.Chain(head: 16, buffers: [], terminated: true)
  let before = guest.read(memory, 512, 132)?
  assert ring.finish_all(queue, memory, [ring.Completed(chain: first, written: 1), ring.Completed(chain: bad, written: 1)]) is Err(errors.VmmError.Guest {..})
  assert guest.read(memory, 512, 132)? == before
  assert ring.finish_all(queue, memory, [ring.Completed(chain: first, written: -1)]) is Err(errors.VmmError.Guest {..})
  assert guest.read(memory, 512, 132)? == before
  assert ring.finish_all(queue, memory, [ring.Completed(chain: first, written: 4294967296)]) is Err(errors.VmmError.Guest {..})
  assert guest.read(memory, 512, 132)? == before
  assert ring.finish_all({...queue, device: end - 4}, memory, [ring.Completed(chain: first, written: 1)]) is Err(errors.VmmError.Guest {..})
  assert guest.read(memory, 512, 132)? == before
  assert ring.finish_all({...queue, next_used: 0}, memory, [ring.Completed(chain: first, written: 1) for _ in range(17)]) is Err(errors.VmmError.Guest {..})
  assert guest.read(memory, 512, 132)? == before
  assert ring.finish_all({...queue, next_used: 0}, memory, [])?.next_used == 0
  assert guest.read(memory, 512, 132)? == before
}
# A used ring that starts at the last word of a page puts the index on one page
# and the first entry on the next; the atomic index store still marks its page
# dirty, so a differential snapshot keeps the publication.
tempdir dir {
  let memory = guest.allocate(dir, 8192)?
  defer guest.release(memory)?
  let _ = guest.take_dirty(memory)?
  let chain = ring.Chain(head: 0, buffers: [ring.Buffer(address: 1024, length: 16, writable: true)], terminated: true)
  let queue = ring.Queue(size: 16, descriptors: 0, driver: 256, device: 4092, ready: true)
  let done = ring.finish_all(queue, memory, [ring.Completed(chain: chain, written: 5)])?
  assert done.next_used == 1
  let dirty = guest.take_dirty(memory)?
  assert dirty == [0, 1]
}
print "available and used ring boundary controls passed"
