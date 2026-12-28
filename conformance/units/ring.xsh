##! Split virtqueues without a device: ring.xsh -- CASE.

use driver
use memory.guest
use told
use virtio.queue.ring

const PAGE = 4096
const A = driver.DATA
const B = driver.DATA + 65536

pure shown(taken: Result[ring.Taken, Error]) -> Str {
  match taken {
    Ok(next) => {
      guard let chain = next.chain else { return "none" }
      let buffers = [f"{buffer.address - driver.DATA}+{buffer.length}{if buffer.writable { "w" } else { "" }}" for buffer in chain.buffers]
      f"{chain.head} [{buffers.join(" ")}]"
    }
    Err(problem) => told.fault(problem)
  }
}

# Takes and finishes count requests and returns their heads.
proc serve(before: ring.Queue, ram: guest.Memory, count: Int, written = 1) -> Result[ring.Queue] {
  var queue = before
  for _ in range(count) {
    let next = ring.take(queue, ram)?
    guard let chain = next.chain else { fail "no request" }
    queue = ring.finish(next.queue, ram, chain, written)?
  }
  Ok(queue)
}

proc split(ram: guest.Memory) {
  driver.chain(ram, 3, [driver.Piece(address: A, length: 16), driver.Piece(address: B, length: 512, writable: true), driver.Piece(address: A + 16, length: 1, writable: true)])
  driver.chain(ram, 0, [driver.Piece(address: A, length: 10), driver.Piece(address: B, length: 6)])
  driver.offer(ram, 0, [3, 0])
  guest.write(ram, A, driver.pattern(1, 16)?)
  guest.write(ram, B, driver.pattern(2, 16)?)
  let queue = driver.queue()
  print f"valid {told.done(ring.validate(queue, ram.ranges))}"
  let first = ring.take(queue, ram)
  let second = ring.take(first?.queue, ram)
  let third = ring.take(second?.queue, ram)
  print f"{shown(first)} {shown(second)} {shown(third)}"
  guard let one = first?.chain else { fail "no request" }
  guard let two = second?.chain else { fail "no request" }
  print f"read {told.bytes_as(ring.read(one, ram, 0, 512), driver.pattern(1, 16)?)}"
  print f"gathered {told.bytes_as(ring.read(two, ram, 8, 4), bytes.concat([driver.pattern(1, 10)?[8..], driver.pattern(2, 2)?]))}"
  let data = driver.pattern(3, 513)?
  print f"write {told.done(ring.write(one, ram, 0, data))} {told.bytes_as(guest.read(ram, B, 512), data[..512])} {told.bytes_as(guest.read(ram, A + 16, 1), data[512..])}"
  let finished = ring.finish(ring.finish(third?.queue, ram, one, 513)?, ram, two, 0)?
  print f"used {driver.used(ram, 0, 2)?} next {finished.next_available} {finished.next_used}"
}

proc cycle(ram: guest.Memory) {
  driver.descriptor(ram, 0, A, 16, flags: driver.NEXT, next: 1)
  driver.descriptor(ram, 1, B, 16, flags: driver.NEXT, next: 0)
  driver.descriptor(ram, 5, A, 1, flags: driver.NEXT, next: 5)
  driver.chain(ram, 8, [driver.Piece(address: A, length: 4)])
  driver.offer(ram, 0, [0, 5, 8])
  var queue = driver.queue()
  for _ in range(3) {
    let next = ring.take(queue, ram)?
    guard let chain = next.chain else { fail "no request" }
    assert chain.terminated == (chain.head == 8)
    print f"{chain.head}: {chain.buffers.len()} buffers"
    queue = ring.finish(next.queue, ram, chain, 0)?
  }
  print f"used {driver.used(ram, 0, 3)?}"
}

proc index(ram: guest.Memory) {
  driver.chain(ram, 15, [driver.Piece(address: A, length: 4)])
  driver.offer(ram, 0, [15])
  let last = ring.take(driver.queue(), ram)
  print f"last slot {shown(last)}"
  for head in [16, 17, 65535] {
    driver.offer(ram, 1, [head])
    print f"head {head}: {shown(ring.take(last?.queue, ram))}"
  }
  for next in [16, 65535] {
    driver.descriptor(ram, 2, A, 4, flags: driver.NEXT, next:)
    driver.offer(ram, 1, [2])
    print f"next {next}: {shown(ring.take(last?.queue, ram))}"
  }
  # Without the flag the index means nothing.
  driver.descriptor(ram, 2, A, 4, next: 65535)
  print f"unused next {shown(ring.take(last?.queue, ram))}"
}

proc length(ram: guest.Memory) {
  let end = ram.size
  driver.chain(ram, 0, [driver.Piece(address: A, length: 0), driver.Piece(address: A, length: 7), driver.Piece(address: end - 4, length: 8), driver.Piece(address: B, length: 0, writable: true), driver.Piece(address: B, length: 3, writable: true)])
  driver.chain(ram, 8, [driver.Piece(address: A, length: 4294967295), driver.Piece(address: end, length: 4294967295, writable: true)])
  driver.offer(ram, 0, [0, 8])
  let first = ring.take(driver.queue(), ram)
  let second = ring.take(first?.queue, ram)
  print f"{shown(first)} {shown(second)}"
  guard let small = first?.chain else { fail "no request" }
  guard let large = second?.chain else { fail "no request" }
  guest.write(ram, A, driver.pattern(4, 32)?)
  guest.write(ram, end - 4, b"tail")
  let start = driver.pattern(4, 7)?
  for wanted in [
    {offset: 0, length: 7, expected: start}, {offset: 3, length: 2, expected: start[3..5]}, {offset: 0, length: 0, expected: b""},
    {offset: 6, length: 3, expected: bytes.concat([start[6..], b"ta"])}, {offset: 8, length: 3, expected: b"ail"}, {offset: 8, length: 4, expected: b""},
    {offset: 15, length: 8, expected: b""}, {offset: 100, length: 1, expected: b""},
  ] { print f"read {wanted.offset} {wanted.length}: {told.bytes_as(ring.read(small, ram, wanted.offset, wanted.length), wanted.expected)}" }
  print f"fits {told.done(ring.write(small, ram, 1, b"ab"))} {told.bytes_as(guest.read(ram, B, 4), b"\x00ab\x00")}"
  print f"too long {told.done(ring.write(small, ram, 1, b"xyz"))} {told.bytes_as(guest.read(ram, B, 4), b"\x00ab\x00")}"
  print f"start of a large buffer {told.bytes_as(ring.read(large, ram, 0, 32), driver.pattern(4, 32)?)}"
  print f"outside {told.done(ring.write(large, ram, 0, b"a"))}"
}

proc order(ram: guest.Memory) {
  for slot in range(6) { driver.chain(ram, slot, [driver.Piece(address: A + slot, length: 1)]) }
  driver.offer(ram, 0, [5, 1, 3, 1])
  var queue = driver.queue()
  var chains: List[ring.Chain] = []
  for _ in range(4) {
    let next = ring.take(queue, ram)?
    queue = next.queue
    if let chain = next.chain { chains += [chain] }
  }
  print f"taken {([f"{chain.head}" for chain in chains]).join(" ")}"
  for position in [2, 0, 3, 1] { queue = ring.finish(queue, ram, chains[position], position + 10)? }
  print f"used {driver.used(ram, 0, 4)?}"
}

proc wrap(ram: guest.Memory, size: Int) {
  for slot in range(size) { driver.chain(ram, slot, [driver.Piece(address: A + slot, length: 1, writable: true)]) }
  var queue = driver.queue(size:, start: 65533)
  driver.offer(ram, 65533, [slot % size for slot in range(3)], size:)
  queue = serve(queue, ram, 3)?
  print f"{queue.next_available} {queue.next_used} {shown(ring.take(queue, ram))}"
  driver.offer(ram, 0, [3 % size, 4 % size], size:)
  queue = serve(queue, ram, 2, written: 9)?
  print f"{queue.next_available} {queue.next_used} {shown(ring.take(queue, ram))}"
  print f"used {driver.used(ram, 65533, 3, size:)?} {driver.used(ram, 65536, 2, size:)?}"
}

proc notify(ram: guest.Memory) {
  driver.chain(ram, 0, [driver.Piece(address: A, length: 1)])
  var queue = driver.queue()
  let idle = ring.settle(queue, ram)?
  driver.offer(ram, 0, [0, 0])
  let once = ring.settle(serve(idle.queue, ram, 2)?, ram)?
  let twice = ring.settle(once.queue, ram)?
  driver.set_flags(ram, 1)
  driver.offer(ram, 2, [0])
  let silent = ring.settle(serve(twice.queue, ram, 1)?, ram)?
  print f"flags: idle {idle.interrupt} batch {once.interrupt} again {twice.interrupt} silenced {silent.interrupt}"
  driver.set_flags(ram, 0)
  driver.want(ram, 4)
  queue = {...silent.queue, event_index: true}
  let lines = collect {
    for count in range(3, 8) {
      driver.offer(ram, count, [0])
      let told_of = ring.settle(serve(queue, ram, 1)?, ram)?
      queue = told_of.queue
      yield f"{count} {told_of.interrupt}"
    }
  }
  print f"event 4: {lines.join(" ")}"
  driver.want(ram, 9)
  driver.offer(ram, 8, [0, 0, 0])
  let batch = ring.settle(serve(queue, ram, 3)?, ram)?
  print f"event 9 in a batch of 8 to 10: {batch.interrupt}"
  let empty = ring.take(batch.queue, ram)
  print f"empty {shown(empty)} wants {driver.wanted(ram)?}"
}

proc reset(ram: guest.Memory) {
  driver.chain(ram, 0, [driver.Piece(address: A, length: 1)])
  driver.offer(ram, 0, [0, 0, 0])
  let used = serve(driver.queue(), ram, 3)?
  # A driver that starts again clears the rings and begins at zero.
  guest.write(ram, 73728, bytes.zero(16384)?)
  let fresh = driver.queue()
  print f"{used.next_available} {used.next_used} then {shown(ring.take(fresh, ram))}"
  driver.offer(ram, 0, [0])
  let again = serve(fresh, ram, 1)?
  print f"{again.next_available} {again.next_used} used {driver.used(ram, 0, 1)?}"
}

proc malformed(ram: guest.Memory) {
  let good = driver.queue()
  let end = ram.size
  let changes = [
    {name: "good", queue: good}, {name: "largest", queue: {...good, size: 256}}, {name: "size 1", queue: {...good, size: 1}},
    {name: "size 0", queue: {...good, size: 0}}, {name: "size 3", queue: {...good, size: 3}}, {name: "size 512", queue: {...good, size: 512}},
    {name: "table by 8", queue: {...good, descriptors: good.descriptors + 8}}, {name: "available by 1", queue: {...good, driver: good.driver + 1}},
    {name: "available by 2", queue: {...good, driver: good.driver + 2}}, {name: "used by 2", queue: {...good, device: good.device + 2}},
    {name: "used by 4", queue: {...good, device: good.device + 4}}, {name: "table at the end", queue: {...good, descriptors: end - 256}},
    {name: "table past the end", queue: {...good, descriptors: end - 240}}, {name: "available past the end", queue: {...good, driver: end - 32}},
    {name: "used past the end", queue: {...good, device: end - 128}}, {name: "used outside", queue: {...good, device: end + PAGE}},
  ]
  for change in changes { print f"{change.name}: {told.done(ring.validate(change.queue, ram.ranges))}" }
  driver.chain(ram, 0, [driver.Piece(address: A, length: 1)])
  driver.offer(ram, 0, [0 for _ in range(16)])
  print f"full {shown(ring.take(good, ram))}"
  driver.offer(ram, 16, [0])
  print f"overfull {shown(ring.take(good, ram))}"
  driver.offer(ram, 65534, [0])
  print f"index went back {shown(ring.take(good, ram))}"
  # An address has 64 bits.
  driver.descriptor(ram, 1, -16, 8)
  driver.descriptor(ram, 2, -16, 8, flags: driver.DEVICE_WRITES)
  driver.offer(ram, 0, [1, 2])
  let source = ring.take(good, ram)?
  let target = ring.take(source.queue, ram)?
  guard let from = source.chain else { fail "no request" }
  guard let to = target.chain else { fail "no request" }
  print f"highest address {told.bytes_as(ring.read(from, ram, 0, 8), b"")} {told.done(ring.write(to, ram, 0, b"a"))}"
}

# Two queues in one memory, served in turns, while the driver changes what a
# taken request pointed to.
proc concurrency(ram: guest.Memory) {
  driver.chain(ram, 0, [driver.Piece(address: A, length: 8)])
  driver.chain(ram, 1, [driver.Piece(address: B, length: 8, writable: true)])
  driver.offer(ram, 0, [0, 1])
  let first = ring.take(driver.queue(), ram)?
  guard let chain = first.chain else { fail "no request" }
  driver.descriptor(ram, 0, ram.size, 4294967295, flags: driver.DEVICE_WRITES)
  driver.offer(ram, 2, [1])
  guest.write(ram, A, driver.pattern(6, 8)?)
  print f"kept {chain.buffers.len()} {chain.buffers[0].length} {told.bytes_as(ring.read(chain, ram, 0, 8), driver.pattern(6, 8)?)}"
  let queue = serve(ring.finish(first.queue, ram, chain, 0)?, ram, 2, written: 8)?
  print f"then {shown(ring.take(queue, ram))} used {driver.used(ram, 0, 3)?}"
}

let ram = driver.memory()?
match args[0] {
  "split" => split(ram)?
  "cycle" => cycle(ram)?
  "index" => index(ram)?
  "length" => length(ram)?
  "order" => order(ram)?
  "avail-wrap" => wrap(ram, 16)?
  "used-wrap" => wrap(ram, 4)?
  "notify" => notify(ram)?
  "reset" => reset(ram)?
  "malformed" => malformed(ram)?
  "concurrency" => concurrency(ram)?
  else => { exit 2 }
}
