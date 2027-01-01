##! The block device on the AArch64 board: bytes, limits, errors and the backing
##! file. The same scenarios as BLK on x86 with the arm64 guest addresses, the
##! board's virtio-mmio window and its GIC interrupt line.

use arm
use disk_arm as disk
use guest
use probe
use session
use virtio_arm as virtio

const SECTORS = 64

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

proc filled(kit: guest.Kit, name = "disk", sectors = SECTORS) -> Result[Bytes] {
  let data = guest.nonce(length: sectors * disk.SECTOR)?
  (kit.dir / name).write(data)
  Ok(data)
}

proc same(kit: guest.Kit, expected: Bytes, name = "disk") -> Result[Str] { Ok(f"file as expected {(kit.dir / name).read_bytes()? == expected}") }

proc reads(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let shown = guest.play_arm64(kit, [
    @virtio.start(0), @disk.all([
      disk.Request(kind: disk.READ), disk.Request(kind: disk.READ, sector: 7, address: at(1), length: 4096),
      disk.Request(kind: disk.READ, address: at(2), length: SECTORS * disk.SECTOR),
    ])?,
    probe.match_bytes(at(0), data[..512]), probe.match_bytes(at(1), data[7 * 512..7 * 512 + 4096]), probe.match_bytes(at(2), data),
    probe.check_zero(at(1) + 4096, 4096), virtio.irq_wait(0),
  ], machine: disk.machine())?
  Ok(f"{shown}\n{same(kit, data)?}")
}

proc writes(kit: guest.Kit) -> Result[Str] {
  let before = filled(kit)?
  let fresh = guest.nonce(length: 4096)?
  let shown = guest.play_arm64(kit, [
    probe.copy(at(0), fresh), @virtio.start(0), @disk.all([
      disk.Request(kind: disk.WRITE, sector: 9, length: 4096), disk.Request(kind: disk.READ, sector: 8, address: at(1), length: 5120),
      disk.Request(kind: disk.WRITE, sector: 63, address: at(0) + 512),
    ])?,
    probe.match_bytes(at(1), bytes.concat([before[8 * 512..9 * 512], fresh, before[17 * 512..18 * 512]])),
  ], machine: disk.machine())?
  Ok(f"{shown}\n{same(kit, bytes.concat([before[..9 * 512], fresh, before[17 * 512..63 * 512], fresh[512..1024]]))?}")
}

proc flush(kit: guest.Kit) -> Result[Str] {
  let shown = collect {
    for cache in ["Writeback", "Unsafe"] {
      (kit.dir / "disk").write(bytes.zero(8192)?)
      let fresh = guest.nonce(length: 512)?
      yield guest.play_arm64(kit, [
        virtio.put(0, 20, 0), virtio.get(0, 16), probe.copy(at(0), fresh), @virtio.start(0, features: if cache == "Writeback" { 512 } else { 0 }),
        @disk.all([disk.Request(kind: disk.WRITE, sector: 3), disk.Request(kind: disk.FLUSH), disk.Request(kind: disk.FLUSH, sector: 5)])?,
      ], machine: guest.Machine(disks: [guest.Disk(cache:)]))?
      yield same(kit, bytes.concat([bytes.zero(1536)?, fresh, bytes.zero(6144)?]))?
    }
  }
  Ok(shown.join("\n"))
}

proc errors(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let shown = guest.play_arm64(kit, [
    @virtio.start(0), @disk.all([
      disk.Request(kind: 99), disk.Request(kind: disk.READ, sector: SECTORS), disk.Request(kind: disk.WRITE, sector: SECTORS),
      disk.Request(kind: disk.READ, sector: 1),
    ])?,
    probe.match_bytes(at(0), data[512..1024]),
  ], machine: disk.machine())?
  Ok(f"{shown}\n{same(kit, data)?}")
}

proc readonly(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  (kit.dir / "disk").chmod(0o400)
  let shown = guest.play_arm64(kit, [
    virtio.put(0, 20, 0), virtio.get(0, 16), @virtio.start(0, features: 32), @disk.all([
      disk.Request(kind: disk.READ), disk.Request(kind: disk.WRITE, sector: 1), disk.Request(kind: disk.READ, sector: 1, address: at(1)),
    ])?,
    probe.match_bytes(at(0), data[..512]), probe.match_bytes(at(1), data[512..1024]),
  ], machine: guest.Machine(disks: [guest.Disk(read_only: true)]))?
  Ok(f"{shown}\n{same(kit, data)?}")
}

proc capacity(kit: guest.Kit) -> Result[Str] {
  let shown = collect {
    for size in [512, 1000, 1048576, 1049000] {
      (kit.dir / "disk").write(bytes.zero(size)?)
      yield f"size {size}"
      yield guest.play_arm64(kit, [
        virtio.get(0, 256), virtio.get(0, 260), @virtio.start(0), @disk.all([
          disk.Request(kind: disk.READ, sector: size / 512 - 1), disk.Request(kind: disk.READ, sector: size / 512),
        ])?,
      ], machine: disk.machine())?
    }
  }
  Ok(shown.join("\n"))
}

proc boundary(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let last = SECTORS - 1
  let shown = guest.play_arm64(kit, [
    @virtio.start(0), @disk.all([
      disk.Request(kind: disk.READ, sector: last), disk.Request(kind: disk.READ, sector: last, address: at(1), length: 1024),
      disk.Request(kind: disk.WRITE, sector: last, address: at(1), length: 1024), disk.Request(kind: disk.READ, sector: -1, address: at(1)),
      disk.Request(kind: disk.WRITE, sector: 36028797018963968, address: at(1)), disk.Request(kind: disk.READ, sector: 2, address: at(1), length: 100),
      disk.Request(kind: disk.READ, sector: 0, address: at(3), length: SECTORS * 512),
    ])?,
    probe.match_bytes(at(0), data[last * 512..]), probe.check_zero(at(1), 4096), probe.match_bytes(at(3), data),
  ], machine: disk.machine())?
  Ok(f"{shown}\n{same(kit, data)?}")
}

proc scattered(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  # Odd addresses in pages far apart, all offered with one notification.
  let places = [at(0) + 4095, at(9) + 1, at(2) + 2048, at(40) + 513]
  let shown = guest.play_arm64(kit, [
    @virtio.start(0),
    @disk.together([disk.Request(kind: disk.READ, sector: 60 - 13 * index, address: places[index], length: 1536) for index in range(4)])?,
    @[probe.match_bytes(places[index], data[(60 - 13 * index) * 512..(63 - 13 * index) * 512]) for index in range(4)],
    @[probe.read(place - 1, width: 1) for place in places],
  ], machine: disk.machine())?
  Ok(shown)
}

proc multiple(kit: guest.Kit) -> Result[Str] {
  let names = ["first", "second", "third"]
  let contents = [filled(kit, name:, sectors: 8)? for name in names]
  let fresh = guest.nonce(length: 512)?
  let started = collect { for index in range(3) { yield @virtio.start(index, first: index) } }
  let first = collect { for index in range(3) { yield @disk.perform(index, 1, disk.Request(kind: disk.READ, sector: index, address: at(index)))? } }
  let shown = guest.play_arm64(kit, [
    probe.copy(at(5), fresh), @started, @first,
    @disk.perform(1, 2, disk.Request(kind: disk.WRITE, sector: 7, address: at(5)))?,
    @[probe.match_bytes(at(index), contents[index][index * 512..index * 512 + 512]) for index in range(3)],
  ], machine: guest.Machine(disks: [guest.Disk(id: name, file: name) for name in names]))?
  Ok([
    shown, same(kit, contents[0], name: "first")?, same(kit, bytes.concat([contents[1][..3584], fresh]), name: "second")?,
    same(kit, contents[2], name: "third")?,
  ].join("\n"))
}

proc reset(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let shown = guest.play_arm64(kit, [
    @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, virtio.put(0, 112, 0), virtio.get(0, 112),
    @disk.queue(0, 2, disk.Request(kind: disk.READ, sector: 1, address: at(1)))?, virtio.notify(0, 0), virtio.done(0, 2, ms: 50),
    @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ, sector: 2, address: at(2)))?,
    probe.match_bytes(at(0), data[..512]), probe.check_zero(at(1), 512), probe.match_bytes(at(2), data[1024..1536]),
  ], machine: disk.machine())?
  Ok(shown)
}

proc cancel(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit, sectors: 2048)?
  let fresh = guest.nonce(length: 65536)?
  let write = disk.Request(kind: disk.WRITE, sector: 1024, length: 65536)
  guest.prepare_arm64(kit, [
    probe.copy(at(0), fresh), @virtio.start(0), @disk.all([write])?, probe.say("writing"), @disk.all([write for _ in range(20)], first: 2)?,
    probe.repeat(1, 255), probe.pause(60000),
  ])
  let running = guest.start(kit, disk.machine())?
  defer session.close(running)?
  let lines = session.play(running, [session.Await("writing"), session.Interrupt("KILL"), session.Finish(3000)])?
  let after = (kit.dir / "disk").read_bytes()?
  Ok(f"{lines.join("\n")}\nwritten {after[524288..589824] == fresh}\nrest untouched {after[..524288] == data[..524288] and after[589824..] == data[589824..]}")
}

proc failed(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  guest.prepare_arm64(kit, [
    @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.say("ready"), arm.uart_read(ms: 20000),
    @disk.all([disk.Request(kind: disk.READ, sector: 40, address: at(1)), disk.Request(kind: disk.READ, sector: 2, address: at(2))], first: 2)?,
    probe.match_bytes(at(2), data[1024..1536]), virtio.get(0, 112),
  ])
  let running = guest.start(kit, disk.machine())?
  let _ = session.play(running, [session.Await("ready")])?
  (kit.dir / "disk").write(data[..8192])
  let _ = session.play(running, [session.Type("x")])?
  guest.finish(running)
}

proc isolation(kit: guest.Kit) -> Result[Str] {
  let base = filled(kit, name: "base")?
  let runs = ["one", "two"] |> par-map(jobs: 2) { |name|
    let own = {...kit, dir: kit.dir / name}
    own.dir.mkdir()
    (kit.dir / "base").copy(to: own.dir / "base")
    let mine = filled(own, name: "mine")?
    let fresh = guest.nonce(length: 4096)?
    let shown = guest.play_arm64(own, [
      probe.copy(at(3), fresh), @virtio.start(0), @virtio.start(1, first: 1), @disk.perform(0, 1, disk.Request(kind: disk.READ, length: 32768))?,
      @disk.perform(1, 1, disk.Request(kind: disk.WRITE, sector: 4, address: at(3), length: 4096))?,
      @disk.perform(1, 2, disk.Request(kind: disk.READ, address: at(1), length: 32768))?, probe.match_bytes(at(0), base),
      probe.match_bytes(at(1), bytes.concat([mine[..2048], fresh, mine[6144..]])),
    ], machine: guest.Machine(disks: [guest.Disk(id: "base", file: "base", read_only: true), guest.Disk(id: "mine", file: "mine")]))?
    [shown, same(own, base, name: "base")?, same(own, bytes.concat([mine[..2048], fresh, mine[6144..]]), name: "mine")?].join("\n")
  } |> collect
  Ok(runs.join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "read" => reads(kit)
    "write" => writes(kit)
    "flush" => flush(kit)
    "error" => errors(kit)
    "readonly" => readonly(kit)
    "capacity" => capacity(kit)
    "boundary" => boundary(kit)
    "scatter-gather" => scattered(kit)
    "multiple" => multiple(kit)
    "reset" => reset(kit)
    "cancel" => cancel(kit)
    "failed" => failed(kit)
    "isolation" => isolation(kit)
    else => fail f"no case BLK/{name}"
  }
}
