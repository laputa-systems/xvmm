##! Split virtqueues on the AArch64 board, driven through a block device. The
##! same scenarios as VQ on x86 with the arm64 guest addresses, the board's
##! virtio-mmio window and its GIC interrupt line 34 for device 0.

use arm
use disk_arm as disk
use guest
use probe
use unit
use virtio_arm as virtio

const EVENT_INDEX = 536870912
const LAST_DESCRIPTOR = 15
const LARGEST = 256

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

pure read(sector: Int, address = virtio.DATA, length = 512) -> disk.Request { disk.Request(kind: disk.READ, sector:, address:, length:) }

# Passing 65536 requests through a queue takes a while on a busy host.
const WRAP_WAIT = 120000

proc play_with(kit: guest.Kit, operations: List[probe.Op], data: Bytes, ms: Int = guest.CONSOLE_WAIT) -> Result[Str] {
  (kit.dir / "disk").write(data)
  guest.play_arm64(kit, operations, machine: disk.machine(), ms:)
}

# Offers a chain the driver must not build and reports what the device made of it.
pure offered(count: Int, buffers: List[virtio.Buffer], sector = 0) -> Result[List[probe.Op]] {
  Ok([
    @disk.prepare(0, count, disk.READ, sector)?, @virtio.chain(0, disk.slot(count), buffers)?, @virtio.offer(0, count, disk.slot(count)),
    virtio.notify(0, 0), virtio.done(0, count, ms: 200), @disk.outcome(0, count),
  ])
}

pure split(data: Bytes) -> Result[List[probe.Op]] {
  let words = collect { for word in range(4) { yield @[virtio.put(0, 20, word), virtio.get(0, 16)] } }
  let registers = [virtio.get(0, offset) for offset in [0, 4, 8, 12, 52, 68, 96, 112, 252]]
  Ok([
    @registers, @words, @virtio.start(0), virtio.get(0, 112), virtio.get(0, 68), @disk.all([read(3), read(1, address: at(1), length: 2048)])?,
    probe.match_bytes(at(0), data[1536..2048]), probe.match_bytes(at(1), data[512..2560]),
  ])
}

pure cycle(data: Bytes) -> Result[List[probe.Op]] {
  let head = virtio.Buffer(address: disk.header(0, 1), length: 16)
  let target = virtio.Buffer(address: at(1), length: 512, writable: true)
  Ok([
    @virtio.start(0), @disk.prepare(0, 1, disk.READ, 0)?, @virtio.chain(0, 0, [head, target])?,
    # The second descriptor leads back to the first.
    virtio.descriptor(0, 1, at(1), 512, flags: virtio.DEVICE_WRITES + virtio.NEXT, next: 0)?, @virtio.offer(0, 1, 0),
    virtio.notify(0, 0), virtio.done(0, 1, ms: 200), @disk.outcome(0, 1),
    @disk.prepare(0, 2, disk.READ, 0)?, virtio.descriptor(0, 3, disk.header(0, 2), 16, flags: virtio.NEXT, next: 3)?, @virtio.offer(0, 2, 3),
    virtio.notify(0, 0), virtio.done(0, 2, ms: 200), @disk.outcome(0, 2),
    @disk.perform(0, 3, read(2))?, probe.match_bytes(at(0), data[1024..1536]),
  ])
}

pure index(data: Bytes) -> Result[List[probe.Op]] {
  let status = virtio.Buffer(address: disk.header(0, 1) + 16, length: 1, writable: true)
  Ok([
    @virtio.start(0), @disk.prepare(0, 1, disk.READ, 0)?,
    virtio.descriptor(0, 0, disk.header(0, 1), 16, flags: virtio.NEXT, next: virtio.SIZE)?, @virtio.offer(0, 1, 0),
    virtio.notify(0, 0), virtio.done(0, 1, ms: 200), @disk.outcome(0, 1),
    virtio.descriptor(0, 0, disk.header(0, 1), 16, flags: virtio.NEXT, next: 65535)?, @virtio.offer(0, 2, 0),
    virtio.notify(0, 0), virtio.done(0, 2, ms: 200), virtio.entry(0, 2),
    # The last slot of the table is as good as the first.
    virtio.descriptor(0, LAST_DESCRIPTOR, disk.header(0, 1), 16, flags: virtio.NEXT, next: 7)?,
    virtio.descriptor(0, 7, at(0), 512, flags: virtio.NEXT + virtio.DEVICE_WRITES, next: 3)?, @virtio.chain(0, 3, [status])?,
    @virtio.offer(0, 3, LAST_DESCRIPTOR), virtio.notify(0, 0), virtio.done(0, 3), @disk.outcome(0, 1), virtio.entry(0, 3), probe.check_zero(at(0), 512),
  ])
}

pure lengths(data: Bytes) -> Result[List[probe.Op]] {
  Ok([
    @virtio.start(0), @disk.all([
      read(0, length: 512), read(0, address: at(1), length: 16384), disk.Request(kind: disk.WRITE, sector: 1, address: at(0), length: 512),
      disk.Request(kind: disk.FLUSH), read(0, address: at(2), length: 0), read(0, address: at(2), length: 511),
    ])?,
    probe.check_zero(at(2), 4096), probe.match_bytes(at(1), data[..16384]),
  ])
}

pure order(data: Bytes) -> Result[List[probe.Op]] {
  let write = disk.Request(kind: disk.WRITE, sector: 5, address: at(3))
  Ok([
    probe.copy(at(3), data[8192..8704]), @virtio.start(0),
    @disk.together([read(5), write, read(5, address: at(1)), disk.Request(kind: disk.FLUSH), read(6, address: at(2))])?,
    probe.match_bytes(at(0), data[2560..3072]), probe.match_bytes(at(1), data[8192..8704]), probe.match_bytes(at(2), data[3072..3584]),
    probe.dump(virtio.used(0), 4 + 8 * 6),
  ])
}

pure available_wrap(data: Bytes) -> Result[List[probe.Op]] {
  let requests = [read(count % 20, address: at(0) + count * 512) for count in range(40)]
  Ok([
    @virtio.start(0), @disk.all(requests)?, probe.dump(virtio.used(0), 4),
    @[probe.match_bytes(at(0) + count * 512, data[count % 20 * 512..count % 20 * 512 + 512]) for count in [0, 15, 16, 17, 31, 32, 39]],
  ])
}

# The 16-bit indexes pass zero after 65536 requests, 256 in each round.
pure used_wrap(data: Bytes) -> Result[List[probe.Op]] {
  let prepared = collect { for count in range(1, 6) { yield @disk.describe(0, count, disk.Request(kind: disk.IDENTIFY, length: 20))? } }
  let setup = [
    @virtio.start(0, size: LARGEST), @prepared,
    @[probe.write(virtio.available(0) + 4 + 2 * entry, disk.slot(entry % 5 + 1), width: 2) for entry in range(LARGEST)],
  ]
  let first = setup.len()
  Ok([
    @setup, probe.add(virtio.available(0), amount: LARGEST * 65536), probe.write(virtio.available(0) + 4, 0, width: 2),
    virtio.notify(0, 0), probe.wait_same(virtio.available(0) + 2, virtio.used(0) + 2, ms: WRAP_WAIT),
    probe.repeat(first, 255), probe.dump(virtio.used(0), 4),
    @disk.all([read(4), read(9, address: at(1))])?, probe.match_bytes(at(0), data[2048..2560]), probe.match_bytes(at(1), data[4608..5120]),
  ])
}

pure notify(data: Bytes) -> Result[List[probe.Op]] {
  let irq = arm.irq_count(intid: 34)
  Ok([
    # A device may look at its queues once when it is started.
    @virtio.start(0), probe.pause(50), @disk.queue(0, 1, read(0))?, virtio.done(0, 1, ms: 50), irq, virtio.notify(0, 0), virtio.done(0, 1), arm.irq_wait(intid: 34),
    virtio.get(0, 96), virtio.put(0, 100, 1), virtio.get(0, 96), virtio.notify(0, 0), virtio.notify(0, 7), probe.pause(10), irq, virtio.get(0, 112),
    @disk.perform(0, 2, read(1, address: at(1)))?, probe.match_bytes(at(1), data[512..1024]), virtio.put(0, 100, 1),
    # With event indexes the driver names the completion it wants to hear of.
    @virtio.start(0, features: EVENT_INDEX), arm.irq_clear(intid: 34), probe.write(virtio.available(0) + 4 + 2 * virtio.SIZE, 1, width: 2),
    @disk.perform(0, 1, read(2))?, probe.pause(5), irq, @disk.perform(0, 2, read(3))?, arm.irq_wait(intid: 34), irq,
    @disk.perform(0, 3, read(4))?, probe.pause(5), irq, probe.dump(virtio.used(0) + 4 + 8 * virtio.SIZE, 2),
  ])
}

pure reset(data: Bytes) -> Result[List[probe.Op]] {
  let state = [virtio.get(0, offset) for offset in [112, 68, 96, 52, 252]]
  Ok([
    @virtio.start(0), @disk.all([read(0), read(1)])?, @state, virtio.put(0, 112, 0), @state,
    arm.irq_clear(intid: 34), @virtio.start(0, first: 1, size: 8), probe.dump(virtio.used(1), 4),
    # Queue 1 of memory now belongs to device 0; its indexes start again.
    @disk.prepare(0, 1, disk.READ, 2)?, @virtio.chain(1, 0, [
      virtio.Buffer(address: disk.header(0, 1), length: 16), virtio.Buffer(address: at(2), length: 512, writable: true),
      virtio.Buffer(address: disk.header(0, 1) + 16, length: 1, writable: true),
    ])?, @virtio.offer(1, 1, 0, size: 8), virtio.notify(0, 0), virtio.done(1, 1), virtio.entry(1, 1, size: 8), probe.match_bytes(at(2), data[1024..1536]), arm.irq_wait(intid: 34),
  ])
}

pure malformed(data: Bytes) -> Result[List[probe.Op]] {
  let head = disk.header(0, 1)
  let target = virtio.Buffer(address: at(1), length: 512, writable: true)
  Ok([
    @virtio.start(0), @offered(1, [virtio.Buffer(address: head, length: 8), target, virtio.Buffer(address: head + 16, length: 1, writable: true)])?,
    @offered(2, [virtio.Buffer(address: disk.header(0, 2), length: 16)])?,
    @offered(3, [virtio.Buffer(address: disk.header(0, 3), length: 16), target])?,
    @offered(4, [virtio.Buffer(address: disk.header(0, 4), length: 16), target, virtio.Buffer(address: disk.header(0, 4) + 16, length: 0, writable: true)])?,
    @offered(5, [virtio.Buffer(address: disk.header(0, 5), length: 16, writable: true), target, virtio.Buffer(address: disk.header(0, 5) + 16, length: 1, writable: true)])?,
    @disk.perform(0, 6, read(7))?, probe.match_bytes(at(0), data[3584..4096]), virtio.get(0, 112),
  ])
}

proc concurrency(kit: guest.Kit) -> Result[Str] {
  let contents = [guest.nonce(length: 32768)? for _ in range(2)]
  (kit.dir / "one").write(contents[0])
  (kit.dir / "two").write(contents[1])
  let counter = arm.SCRATCH
  let requests = [[read(sector * 4, address: at(4 * device) + sector * 2048, length: 2048) for sector in range(5)] for device in range(2)]
  let offers = collect {
    for number in range(5) { for device in range(2) { yield @disk.queue(device, number + 1, requests[device][number])? } }
  }
  guest.play_arm64(kit, [
    @virtio.start(0), @virtio.start(1, first: 1), arm.start_cpu(1), arm.run_cpu(1, counter, 2000000), @offers,
    virtio.notify(1, 0), virtio.notify(0, 0), virtio.done(0, 5), virtio.done(1, 5), probe.wait_memory(counter, 2000000, width: 8, ms: 10000),
    @[probe.match_bytes(at(4 * device), contents[device][..10240]) for device in range(2)], probe.read(counter, width: 8),
  ], machine: guest.Machine(vcpus: 2, disks: [guest.Disk(id: "one", file: "one"), guest.Disk(id: "two", file: "two")]))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  return concurrency(kit) when name == "concurrency"
  if name == "malformed" {
    let dir = kit.dir / "short-io"
    dir.mkdir()
    # The Linux-only seccomp guard around the block unit is not on macOS.
    let result = unit.evaluate({...kit, dir}, "block", words: ["short-headers"])?
    fail "missing short-header refusal" unless result == "short headers refused\n"
  }
  let data = guest.nonce(length: 32768)?
  let operations = match name {
    "split" => split(data)?
    "cycle" => cycle(data)?
    "index" => index(data)?
    "length" => lengths(data)?
    "order" => order(data)?
    "avail-wrap" => available_wrap(data)?
    "used-wrap" => used_wrap(data)?
    "notify" => notify(data)?
    "reset" => reset(data)?
    "malformed" => malformed(data)?
    else => { fail f"no case VQ/{name}" }
  }
  play_with(kit, operations, data, ms: if name == "used-wrap" { WRAP_WAIT } else { guest.CONSOLE_WAIT })
}
