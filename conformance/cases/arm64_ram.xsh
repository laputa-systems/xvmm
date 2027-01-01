##! Guest memory on the AArch64 board: what devices and guests can reach. The
##! same scenarios as RAM on x86 with the arm64 guest addresses: RAM is one
##! contiguous range from arm.BASE, so the hole case checks the two ends of it
##! instead of the x86 low/high split, and zero checks the arm64 RAM range.

use arm
use disk_arm as disk
use guest
use probe
use virtio_arm as virtio

const MIB = 1048576
const GIB = 1073741824
const END = arm.BASE + 134217728

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

pure read(sector: Int, address: Int, length = 512) -> disk.Request { disk.Request(kind: disk.READ, sector:, address:, length:) }

pure write(sector: Int, address: Int, length = 512) -> disk.Request { disk.Request(kind: disk.WRITE, sector:, address:, length:) }

proc with_disk(kit: guest.Kit, operations: List[probe.Op], data: Bytes, memory = 128) -> Result[Str] {
  (kit.dir / "disk").write(data)
  let shown = guest.play_arm64(kit, operations, machine: guest.Machine(memory:, disks: [guest.Disk()]))?
  Ok(f"{shown}\ndisk unchanged {(kit.dir / "disk").read_bytes()? == data}")
}

pure overflow(data: Bytes) -> Result[List[probe.Op]] {
  Ok([
    @virtio.start(0), @disk.all([
      read(0, -512), read(0, -256), write(0, -512), read(0, 4611686018427387392), read(0, at(0), length: 4294966784), read(1, at(0)),
    ])?,
    probe.match_bytes(at(0), data[512..1024]), probe.check_zero(at(1), 4096),
  ])
}

pure edge(data: Bytes) -> Result[List[probe.Op]] {
  let status = virtio.Buffer(address: at(9), length: 1, writable: true)
  Ok([
    @virtio.start(0), @disk.all([
      read(0, END - 512), read(1, END - 511), read(1, END), write(1, END - 256), read(2, at(0), length: 4096), read(3, END - 4096, length: 3584),
    ])?,
    probe.match_bytes(END - 4096, data[1536..5120]), probe.match_bytes(END - 512, data[..512]), probe.match_bytes(at(0), data[1024..5120]),
    # A header whose second half is outside memory.
    @virtio.chain(0, disk.slot(7), [virtio.Buffer(address: END - 8, length: 16), virtio.Buffer(address: at(1), length: 512, writable: true), status])?,
    @virtio.offer(0, 7, disk.slot(7)), virtio.notify(0, 0), virtio.done(0, 7, ms: 200), virtio.entry(0, 7),
    @disk.perform(0, 8, read(4, at(2)))?, probe.match_bytes(at(2), data[2048..2560]),
  ])
}

# The arm64 RAM is one range from arm.BASE for the machine's memory: the last
# sector inside it reads, anything that straddles either end or lies outside
# is refused, and the first sector inside reads again.
pure hole(data: Bytes) -> Result[List[probe.Op]] {
  let start = arm.BASE
  let finish = END
  Ok([
    probe.info(), @virtio.start(0), @disk.all([
      read(0, finish - 512), read(1, finish - 256), read(1, finish), read(1, start - 512), read(1, start - 256), read(2, start), read(3, start + 512),
    ])?,
    probe.match_bytes(finish - 512, data[..512]),
  ])
}

pure alignment(data: Bytes) -> Result[List[probe.Op]] {
  let ring = [virtio.put(0, 48, 0), virtio.put(0, 56, virtio.SIZE), virtio.put(0, 132, 0), virtio.put(0, 148, 0), virtio.put(0, 164, 0)]
  let attempt = collect {
    for {table, available, used} in [{table: 8, available: 0, used: 0}, {table: 0, available: 1, used: 0}, {table: 0, available: 0, used: 2}] {
      yield @[
        virtio.put(0, 112, 0), @virtio.negotiate(0), @ring, virtio.put(0, 128, virtio.table(0) + table), virtio.put(0, 144, virtio.available(0) + available),
        virtio.put(0, 160, virtio.used(0) + used), virtio.put(0, 68, 1), virtio.get(0, 68), virtio.put(0, 112, 15), virtio.get(0, 112),
      ]
    }
  }
  Ok([
    @attempt, @virtio.start(0), virtio.get(0, 112), @disk.all([read(0, at(0) + 1), read(1, at(1) + 4095), read(2, at(2) + 7, length: 8192)])?,
    probe.match_bytes(at(0) + 1, data[..512]), probe.match_bytes(at(1) + 4095, data[512..1024]), probe.match_bytes(at(2) + 7, data[1024..9216]),
  ])
}

pure status(count: Int) -> virtio.Buffer { virtio.Buffer(address: disk.header(0, count) + 16, length: 1, writable: true) }

pure permissions(data: Bytes) -> Result[List[probe.Op]] {
  Ok([
    @virtio.start(0), probe.copy(at(0), data[4096..4608]),
    # A read into a buffer the driver marked as read-only.
    @disk.prepare(0, 1, disk.READ, 0)?, @virtio.chain(0, 0, [virtio.Buffer(address: disk.header(0, 1), length: 16), virtio.Buffer(address: at(0), length: 512), status(1)])?,
    @virtio.offer(0, 1, 0), virtio.notify(0, 0), virtio.done(0, 1, ms: 200), @disk.outcome(0, 1), probe.match_bytes(at(0), data[4096..4608]),
    # A write from a buffer only the device may write.
    @disk.prepare(0, 2, disk.WRITE, 1)?, @virtio.chain(0, 3, [
      virtio.Buffer(address: disk.header(0, 2), length: 16), virtio.Buffer(address: at(0), length: 512, writable: true), status(2),
    ])?,
    @virtio.offer(0, 2, 3), virtio.notify(0, 0), virtio.done(0, 2, ms: 200), @disk.outcome(0, 2),
    # A status byte the device may not write.
    @disk.prepare(0, 3, disk.READ, 2)?, @virtio.chain(0, 6, [
      virtio.Buffer(address: disk.header(0, 3), length: 16), virtio.Buffer(address: at(1), length: 512, writable: true), {...status(3), writable: false},
    ])?,
    @virtio.offer(0, 3, 6), virtio.notify(0, 0), virtio.done(0, 3, ms: 200), @disk.outcome(0, 3),
    @disk.perform(0, 4, read(3, at(2)))?, probe.match_bytes(at(2), data[1536..2048]),
  ])
}

pure lifetime(data: Bytes) -> Result[List[probe.Op]] {
  let rounds = collect {
    for round in range(4) {
      yield @[@virtio.start(0), @disk.all([read(round, at(round)), read(round + 8, at(round) + 512)])?, virtio.put(0, 112, 0)]
      yield @[probe.fill(virtio.table(0), 65536, 90), virtio.notify(0, 0), probe.pause(2), probe.checksum(virtio.table(0), 65536)]
    }
  }
  Ok([@rounds, @[probe.match_bytes(at(round), data[round * 512..round * 512 + 512]) for round in range(4)]])
}

proc isolation(kit: guest.Kit) -> Result[Str] {
  let runs = [3, 5] |> par-map(jobs: 2) { |seed|
    let own = {...kit, dir: kit.dir / f"{seed}"}
    own.dir.mkdir()
    guest.play_arm64(own, [
      probe.check_zero(arm.BASE + 32 * MIB, 32 * MIB), probe.pattern(arm.BASE + 32 * MIB, 32 * MIB, seed), probe.pause(200),
      probe.check_pattern(arm.BASE + 32 * MIB, 32 * MIB, seed),
      probe.pattern(arm.BASE + 32 * MIB, 32 * MIB, seed + 100), probe.pause(200), probe.check_pattern(arm.BASE + 32 * MIB, 32 * MIB, seed + 100),
    ])?
  } |> collect
  Ok(runs.join("\n"))
}

pure mutation(data: Bytes) -> Result[List[probe.Op]] {
  let head = disk.header(0, 1)
  Ok([
    @virtio.start(0), @disk.perform(0, 1, read(0, at(0)))?, probe.match_bytes(at(0), data[..512]),
    # The same chain with another sector, then another buffer: the device must read both again.
    probe.write(head + 8, 9, width: 8), @virtio.offer(0, 2, 0), virtio.notify(0, 0), virtio.done(0, 2), probe.match_bytes(at(0), data[4608..5120]),
    probe.write(virtio.table(0) + 16, at(3), width: 8), @virtio.offer(0, 3, 0), virtio.notify(0, 0), virtio.done(0, 3), probe.match_bytes(at(3), data[4608..5120]),
    probe.fill(at(3), 512, 0), probe.write(head + 8, 1000000, width: 8), @virtio.offer(0, 4, 0), virtio.notify(0, 0), virtio.done(0, 4), virtio.entry(0, 4), probe.check_zero(at(3), 512),
  ])
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  let data = guest.nonce(length: 32768)?
  match name {
    "overflow" => with_disk(kit, overflow(data)?, data)
    "edge" => with_disk(kit, edge(data)?, data)
    "hole" => with_disk(kit, hole(data)?, data)
    "alignment" => with_disk(kit, alignment(data)?, data)
    "permissions" => with_disk(kit, permissions(data)?, data)
    "lifetime" => with_disk(kit, lifetime(data)?, data)
    "zero" => guest.play_arm64(kit, [
      # The device tree occupies the last 2 MiB of RAM, so zeros are checked up to it.
      probe.info(), probe.check_zero(arm.BASE + MIB * 16, 238 * MIB), probe.check_zero(arm.BASE, 4096), probe.fill(arm.BASE + 100 * MIB, MIB, 255),
      probe.check_zero(arm.BASE + 101 * MIB, MIB),
    ], machine: guest.Machine(memory: 256))
    "isolation" => isolation(kit)
    "mutation" => with_disk(kit, mutation(data)?, data)
    else => fail f"no case RAM/{name}"
  }
}
