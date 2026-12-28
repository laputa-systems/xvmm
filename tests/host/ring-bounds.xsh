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
print "available and used ring boundary controls passed"
