##! The block device without a guest: block.xsh -- CASE.

use contracts.machine
use devices.block.block
use driver
use memory.guest
use told
use virtio.queue.ring

const SECTOR = 512
const SECTORS = 32
const READ = 0
const WRITE = 1
const FLUSH = 4
const IDENTIFY = 8
const HEADERS = driver.DATA
const BUFFERS = driver.DATA + 65536
const UNTOUCHED = 238

type Request = {kind: Int, sector: Int = 0, address: Int = BUFFERS, length: Int = SECTOR}

# A device, its queue and how many requests its driver made.
type Rig = {ram: guest.Memory, device: block.Block, queue: ring.Queue, count: Int = 0}

proc content(name: Str, seed: Int, length = SECTORS * SECTOR) -> Result[Bytes] {
  let data = driver.pattern(seed, length)?
  fp"{name}".write(data)
  Ok(data)
}

pure drive(name = "disk", read_only = false, writeback = false) -> machine.Drive {
  machine.Drive(id: name, path: fp"{name}", root: false, read_only:, writeback:)
}

proc rigged(description: machine.Drive) -> Result[Rig] {
  Ok(Rig(ram: driver.memory()?, device: block.open(description)?, queue: driver.queue()))
}

pure slot(count: Int) -> Int { count % 5 * 3 }

pure header(count: Int) -> Int { HEADERS + count % 5 * 64 }

# Puts a request into the ring.
proc put(rig: Rig, request: Request, header_length = 16) -> Result[Rig] {
  let at = header(rig.count)
  guest.write(rig.ram, at, bytes.concat([bytes.pack_le(request.kind, 4)?, bytes.zero(4)?, bytes.pack_signed(request.sector, 8, "little")?, bytes.pack_le(UNTOUCHED, 1)?]))
  let data = if request.kind == FLUSH { [] } else { [driver.Piece(address: request.address, length: request.length, writable: request.kind != WRITE)] }
  driver.chain(rig.ram, slot(rig.count), [driver.Piece(address: at, length: header_length), @data, driver.Piece(address: at + 16, length: 1, writable: true)])
  driver.offer(rig.ram, rig.count, [slot(rig.count)])
  Ok({...rig, count: rig.count + 1})
}

proc notified(rig: Rig) -> Result[Rig] {
  let done = block.notify(rig.device, [rig.queue], rig.ram, 0)?
  Ok({...rig, device: done.device, queue: done.queues[0]})
}

# The used length and the status of the request with this number, or that there is none.
proc outcome(rig: Rig, number: Int) -> Result[Str] {
  let used = driver.used(rig.ram, number, 1)?.split(" ")
  if used[0].parse_int()? <= number { return Ok("not finished") }
  let status = bytes.unpack_le(guest.read(rig.ram, header(number) + 16, 1)?, 1)?
  Ok(f"{used[1][1..-1].split(":")[1]}/{status}")
}

proc perform(rig: Rig, name: Str, request: Request) -> Result[Rig] {
  let after = notified(put(rig, request)?)?
  print f"{name}: {outcome(after, after.count - 1)?}"
  Ok(after)
}

proc memory(rig: Rig, address: Int, expected: Bytes) -> Result[Bool] { Ok(guest.read(rig.ram, address, expected.len())? == expected) }

proc reads() {
  let data = content("disk", 1)?
  var rig = rigged(drive())?
  rig = perform(rig, "first", Request(kind: READ))?
  rig = perform(rig, "several", Request(kind: READ, sector: 5, address: BUFFERS + 4097, length: 4096))?
  rig = perform(rig, "all", Request(kind: READ, address: BUFFERS + 65536, length: SECTORS * SECTOR))?
  print f"memory {memory(rig, BUFFERS, data[..512])?} {memory(rig, BUFFERS + 4097, data[2560..6656])?} {memory(rig, BUFFERS + 65536, data)?}"
  print f"around {memory(rig, BUFFERS + 512, bytes.zero(3585)?)?} {memory(rig, BUFFERS + 8193, bytes.zero(100)?)?}"
}

proc writes() {
  let data = content("disk", 1)?
  let fresh = driver.pattern(9, 1024)?
  var rig = rigged(drive())?
  guest.write(rig.ram, BUFFERS, fresh)
  rig = perform(rig, "write", Request(kind: WRITE, sector: 3, length: 1024))?
  rig = perform(rig, "read back", Request(kind: READ, sector: 2, address: BUFFERS + 8192, length: 2048))?
  let expected = bytes.concat([data[..1536], fresh, data[2560..]])
  print f"memory {memory(rig, BUFFERS + 8192, expected[1024..3072])?}"
  print f"file {p"disk".read_bytes()? == expected}"
}

proc flush() {
  for writeback in [false, true] {
    let _ = content("disk", 1)?
    var rig = rigged(drive(writeback:))?
    print f"writeback {writeback}: offers flush {block.features(rig.device).bit_and(512) != 0}"
    rig = perform(rig, "write", Request(kind: WRITE, sector: 1))?
    rig = perform(rig, "flush", Request(kind: FLUSH))?
    rig = perform(rig, "flush elsewhere", Request(kind: FLUSH, sector: 1000000))?
    print f"file {p"disk".read_bytes()?[512..1024] == bytes.zero(512)?}"
  }
}

proc errors() {
  let data = content("disk", 1)?
  var rig = rigged(drive())?
  rig = perform(rig, "unknown type", Request(kind: 99))?
  rig = perform(rig, "discard", Request(kind: 11))?
  rig = perform(rig, "buffer outside RAM", Request(kind: READ, address: rig.ram.size))?
  rig = perform(rig, "buffer across the end", Request(kind: READ, address: rig.ram.size - 256))?
  rig = perform(rig, "name", Request(kind: IDENTIFY, length: 20))?
  rig = perform(rig, "after errors", Request(kind: READ, sector: 1))?
  print f"memory {memory(rig, BUFFERS, data[512..1024])?} file {p"disk".read_bytes()? == data}"
}

proc readonly() {
  let data = content("disk", 1)?
  p"disk".chmod(0o400)
  var rig = rigged(drive(read_only: true))?
  print f"offers read-only {block.features(rig.device).bit_and(32) != 0}"
  rig = perform(rig, "read", Request(kind: READ))?
  rig = perform(rig, "write", Request(kind: WRITE, sector: 1, address: BUFFERS + 4096))?
  rig = perform(rig, "read again", Request(kind: READ, sector: 1))?
  print f"memory {memory(rig, BUFFERS, data[512..1024])?} file {p"disk".read_bytes()? == data}"
  p"disk".chmod(0o600)
  print f"writable {block.features(rigged(drive())?.device).bit_and(32) != 0}"
}

proc capacity() {
  for size in [512, 1000, 16384, 16385] {
    let _ = content("disk", 1, length: size)?
    var rig = rigged(drive())?
    let configuration = block.configuration(rig.device)
    print f"{size}: {bytes.unpack_le(configuration, 8)?} sectors"
    rig = perform(rig, "last", Request(kind: READ, sector: size / 512 - 1))?
    rig = perform(rig, "past", Request(kind: READ, sector: size / 512))?
  }
}

# Linux x86-64 only. Kill this disposable process on pread64, pwrite64,
# pwritev2, fsync or fdatasync, including calls whose results the backend
# discards.
proc forbid_backend_io() {
  let host = system.uname()?
  assert host.sysname == "Linux" and host.machine == "x86_64"
  let load_number = b"\x20\x00\x00\x00\x00\x00\x00\x00"
  let kill = b"\x06\x00\x00\x00\x00\x00\x00\x80"
  let allow = b"\x06\x00\x00\x00\x00\x00\xff\x7f"
  let checks = collect {
    for number in [17, 18, 74, 75, 328] {
      yield b"\x15\x00\x00\x01"
      yield bytes.pack_le(number, 4)?
      yield kill
    }
  }
  linux.set_no_new_privs()
  linux.set_seccomp_filter(bytes.concat([load_number, @checks, allow]))
}

proc short_headers(guard_io = false) {
  let data = content("short", 1)?
  let sentinel = driver.pattern(9, SECTOR)?
  var rig = rigged(drive(name: "short", writeback: true))?
  if guard_io {
    rig = notified(put(rig, Request(kind: READ, sector: 7))?)?
    assert outcome(rig, 0)? == "513/0"
    assert memory(rig, BUFFERS, data[3584..4096])?
    forbid_backend_io()
  }
  guest.write(rig.ram, BUFFERS, sentinel)
  for kind in [READ, WRITE, FLUSH] {
    rig = notified(put(rig, Request(kind: kind), header_length: 8)?)?
    assert outcome(rig, rig.count - 1)? == "0/238"
    assert memory(rig, BUFFERS, sentinel)?
    assert p"short".read_bytes()? == data
  }
  if !guard_io {
    rig = notified(put(rig, Request(kind: READ, sector: 7))?)?
    assert outcome(rig, rig.count - 1)? == "513/0"
    assert memory(rig, BUFFERS, data[3584..4096])?
  }
  block.close(rig.device)
}

proc boundary() {
  short_headers()
  let data = content("disk", 1)?
  var rig = rigged(drive())?
  let last = SECTORS - 1
  for {name, request} in [
    {name: "last", request: Request(kind: READ, sector: last)}, {name: "over the end", request: Request(kind: READ, sector: last, length: 1024, address: BUFFERS + 4096)},
    {name: "write over the end", request: Request(kind: WRITE, sector: last, length: 1024, address: BUFFERS + 4096)},
    {name: "negative", request: Request(kind: READ, sector: -1, address: BUFFERS + 4096)}, {name: "wraps to zero", request: Request(kind: WRITE, sector: 36028797018963968, address: BUFFERS + 4096)},
    {name: "part of a sector", request: Request(kind: READ, sector: 2, length: 100, address: BUFFERS + 4096)}, {name: "nothing", request: Request(kind: READ, sector: 2, length: 0)},
    {name: "all", request: Request(kind: READ, length: SECTORS * SECTOR, address: BUFFERS + 65536)},
  ] { rig = perform(rig, name, request)? }
  print f"memory {memory(rig, BUFFERS, data[last * 512..])?} {memory(rig, BUFFERS + 4096, bytes.zero(4096)?)?} {memory(rig, BUFFERS + 65536, data)?}"
  print f"file {p"disk".read_bytes()? == data}"
}

proc isolation() {
  let first = content("first", 1)?
  let second = content("second", 2)?
  var one = rigged(drive(name: "first"))?
  var two = rigged(drive(name: "second"))?
  guest.write(one.ram, BUFFERS, driver.pattern(8, 512)?)
  one = perform(one, "write to the first", Request(kind: WRITE, sector: 4))?
  two = perform(two, "read the second", Request(kind: READ, sector: 4))?
  print f"memory {memory(two, BUFFERS, second[2048..2560])?} files {p"first".read_bytes()? == bytes.concat([first[..2048], driver.pattern(8, 512)?, first[2560..]])} {p"second".read_bytes()? == second}"
}

# How many descriptors this process has.
proc descriptors() -> Result[Int] { Ok((fs.children(p"/dev/fd")? |> collect).len()) }

match args[0] {
  "short-io" => {
    short_headers(guard_io: true)
    print "short headers refused"
  }
  # Without the seccomp guard, which only exists on Linux.
  "short-headers" => {
    short_headers()
    print "short headers refused"
  }
  "read" => reads()?
  "write" => writes()?
  "flush" => flush()?
  "error" => errors()?
  "readonly" => readonly()?
  "capacity" => capacity()?
  "boundary" => boundary()?
  "scatter-gather" => {
    let data = content("disk", 1)?
    var one = rigged(drive())?
    # One header, four pieces in pages far apart and out of order, one status.
    let places = [BUFFERS + 40961, BUFFERS + 4095, BUFFERS + 200000, BUFFERS + 12288]
    let sizes = [100, 924, 1, 1023]
    guest.write(one.ram, header(0), bytes.concat([bytes.pack_le(READ, 4)?, bytes.zero(4)?, bytes.pack_le(6, 8)?, bytes.pack_le(UNTOUCHED, 1)?]))
    driver.chain(one.ram, 0, [
      driver.Piece(address: header(0), length: 16), @[driver.Piece(address: places[index], length: sizes[index], writable: true) for index in range(4)],
      driver.Piece(address: header(0) + 16, length: 1, writable: true),
    ])
    driver.offer(one.ram, 0, [0])
    one = notified({...one, count: 1})?
    print f"pieces: {outcome(one, 0)?}"
    var at = 3072
    for index in range(4) {
      print f"piece {index} {memory(one, places[index], data[at..at + sizes[index]])?} next byte {memory(one, places[index] + sizes[index], b"\x00")?}"
      at += sizes[index]
    }
  }
  "multiple" => {
    let data = content("disk", 1)?
    var one = rigged(drive())?
    for number in range(5) { one = put(one, Request(kind: READ, sector: 30 - number * 7, address: BUFFERS + number * 4096))? }
    let done = block.notify(one.device, [one.queue], one.ram, 0)?
    one = {...one, device: done.device, queue: done.queues[0]}
    print f"finished {driver.used(one.ram, 0, 5)?} interrupts {done.interrupts.len()}"
    print f"memory {([f"{memory(one, BUFFERS + number * 4096, data[(30 - number * 7) * 512..(31 - number * 7) * 512])?}" for number in range(5)]).join(" ")}"
    let again = block.notify(one.device, [one.queue], one.ram, 0)?
    print f"nothing new: interrupts {again.interrupts.len()} next {again.queues[0].next_used}"
  }
  "reset" => {
    let data = content("disk", 1)?
    var one = rigged(drive())?
    one = perform(one, "before", Request(kind: READ))?
    one = put(one, Request(kind: READ, sector: 1, address: BUFFERS + 4096))?
    one = {...one, device: block.reset(one.device)?}
    print f"offered: {outcome(one, 1)?} memory {memory(one, BUFFERS + 4096, bytes.zero(512)?)?}"
    guest.write(one.ram, 65536, bytes.zero(32768)?)
    one = {...one, queue: driver.queue(), count: 0}
    one = perform(one, "after", Request(kind: READ, sector: 2, address: BUFFERS + 8192))?
    print f"memory {memory(one, BUFFERS + 8192, data[1024..1536])?} sectors {bytes.unpack_le(block.configuration(one.device), 8)?}"
  }
  "cancel" => {
    let _ = content("disk", 1)?
    let before = descriptors()?
    let device = block.open(drive())?
    print f"open holds descriptors {descriptors()? > before}"
    print f"close {told.done(block.close(device))} leaves {descriptors()? - before}"
  }
  "failed" => {
    for {name, description} in [{name: "missing", description: drive(name: "absent")}, {name: "directory", description: drive(name: "directory")}] {
      if name == "directory" { p"directory".mkdir() }
      print f"{name}: {if let Ok(_) = block.open(description) { "opened" } else { "refused" }}"
    }
    let data = content("disk", 1)?
    var one = rigged(drive())?
    # Another process cuts the file.
    p"disk".write(data[..4096])
    one = perform(one, "gone", Request(kind: READ, sector: 20))?
    one = perform(one, "still there", Request(kind: READ, sector: 7, address: BUFFERS + 4096))?
    print f"memory {memory(one, BUFFERS + 4096, data[3584..4096])?}"
  }
  "isolation" => isolation()?
  else => { exit 2 }
}
