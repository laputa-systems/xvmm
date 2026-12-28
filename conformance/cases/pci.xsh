##! The PCI root and the virtio block device on it.

use bus
use capture
use disk
use guest
use probe
use session
use virtio

const VECTOR = probe.VECTOR + 1
const SECTORS = 64

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

pure machine(cache: Str? = null) -> guest.Machine { guest.Machine(disks: [guest.Disk(cache:)], pci: true) }

proc filled(kit: guest.Kit, name = "disk") -> Result[Bytes] {
  let data = guest.nonce(length: SECTORS * disk.SECTOR)?
  (kit.dir / name).write(data)
  Ok(data)
}

proc same(kit: guest.Kit, expected: Bytes) -> Result[Str] { Ok(f"file as expected {(kit.dir / "disk").read_bytes()? == expected}") }

proc root(kit: guest.Kit) -> Result[Str] {
  let _ = filled(kit)?
  guest.play(kit, [
    @bus.by_port(0), @bus.by_port(1), @bus.by_port(2), @bus.by_port(31), probe.read(bus.space(0)), probe.read(bus.space(2)), probe.read(bus.space(0, number: 1)),
    probe.dump(bus.space(0), 64), probe.dump(bus.space(1), 16), probe.dump(bus.space(1, offset: 24), 152), @bus.open(1),
    probe.read(bus.space(1, offset: 4)), probe.write(bus.space(1), 305419896), probe.read(bus.space(1)), probe.write(bus.space(1, offset: 60), 171, width: 1),
    probe.read(bus.space(1, offset: 60)), probe.read(bus.space(1, offset: 9), width: 1), probe.read(bus.space(1, offset: 10), width: 2),
  ], machine: machine())
}

proc disabled(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let shown = collect {
    for pci in [true, false] {
      yield guest.play(kit, [
        @bus.by_port(0), @bus.by_port(1), probe.info(), @(if pci { bus.start() } else { virtio.start(0) }),
        @(if pci { bus.perform(1, disk.Request(kind: disk.READ))? } else { disk.perform(0, 1, disk.Request(kind: disk.READ))? }), probe.match_bytes(at(0), data[..512]),
      ], machine: {...machine(), pci})?
    }
  }
  Ok(shown.join("\n"))
}

# A free place for the registers.
const ELSEWHERE = 3758096384

pure place(low: Int, high = 0) -> List[probe.Op] { [probe.write(bus.space(1, offset: 16), low), probe.write(bus.space(1, offset: 20), high)] }

proc relocate(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  guest.play(kit, [
    @bus.open(1), probe.load_base(2, bus.space(1, offset: 16)), bus.decode(1, false),
    @place(4294967295, high: 4294967295), probe.read(bus.space(1, offset: 16)), probe.read(bus.space(1, offset: 20)),
    @place(ELSEWHERE), bus.decode(1, true), probe.read(bus.space(1, offset: 16)), probe.read(ELSEWHERE + 18, width: 2), probe.read(bus.register(2, 18), width: 2),
    @bus.start(), @bus.perform(1, disk.Request(kind: disk.READ, sector: 5))?, probe.match_bytes(at(0), data[2560..3072]), probe.irq_wait(vector: VECTOR),
    bus.decode(1, false), @place(ELSEWHERE + 524288), bus.decode(1, true), @bus.open(1),
    @bus.perform(2, disk.Request(kind: disk.READ, sector: 6, address: at(1)))?, probe.match_bytes(at(1), data[3072..3584]),
    probe.read(ELSEWHERE + 18, width: 2), probe.irq_wait(vector: VECTOR, count: 2),
  ], machine: machine())
}

proc refuse(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let _ = filled(kit, name: "second")?
  let places = [["memory", "33554432"], ["interrupt controller", "4276092928"], ["configuration space", "4005560320"]]
  let shown = collect {
    for entry in places {
      yield entry[0]
      yield guest.play(kit, [
        probe.fill(33554432, 64, 90), @bus.open(1), probe.load_base(3, bus.space(1, offset: 16)), bus.decode(1, false), @place(entry[1].parse_int()?),
        bus.decode(1, true), probe.read(33554432, width: 8), probe.read(bus.space(0)), probe.processor(), probe.read(bus.register(3, 18), width: 2),
        bus.decode(1, false), probe.write(bus.space(1, offset: 16), 3758096384), bus.decode(1, true), @bus.start(),
        @bus.perform(1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), data[..512]),
      ], machine: machine())?
    }
  }
  # The registers of one device put onto those of another.
  let shared = guest.play(kit, [
    @bus.start(), @bus.open(2), bus.decode(2, false), probe.write(bus.space(2, offset: 16), 3758096384), bus.decode(2, true),
    probe.read(3758096384 + 18, width: 2), bus.decode(1, false), @place(ELSEWHERE), bus.decode(1, true),
    @bus.perform(1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), data[..512]), probe.read(3758096384 + 20, width: 1),
  ], machine: guest.Machine(disks: [guest.Disk(), guest.Disk(id: "second", file: "second")], pci: true))?
  Ok([@shown, "another device", shared].join("\n"))
}

proc immutable(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  guest.play(kit, [
    @bus.open(1), probe.write(bus.register(1, 22), 0, width: 2), probe.read(bus.register(1, 24), width: 2), probe.write(bus.register(1, 24), 8, width: 2),
    probe.read(bus.register(1, 24), width: 2), @bus.start(), probe.write(bus.register(1, 24), 4, width: 2), probe.write(bus.register(1, 28), 0, width: 2),
    probe.write(bus.register(1, 32), 4096), probe.write(bus.register(1, 40), 8192), probe.write(bus.register(1, 48), 12288),
    probe.read(bus.register(1, 24), width: 2), probe.read(bus.register(1, 28), width: 2), probe.read(bus.register(1, 32)), probe.read(bus.register(1, 40)),
    probe.read(bus.register(1, 48)), @bus.perform(1, disk.Request(kind: disk.READ, sector: 3))?, probe.match_bytes(at(0), data[1536..2048]),
    probe.write(bus.register(1, 22), 1, width: 2), probe.read(bus.register(1, 24), width: 2), probe.read(bus.register(1, 26), width: 2),
  ], machine: machine())
}

proc notifications(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  guest.play(kit, [
    @bus.start(), probe.pause(50), @disk.queue(0, 1, disk.Request(kind: disk.READ))?, probe.pause(50), probe.read(virtio.used(0) + 2, width: 2),
    probe.write(bus.register(1, 24576 + 4), 1, width: 2), probe.pause(50), probe.read(virtio.used(0) + 2, width: 2), bus.notify(), virtio.done(0, 1),
    @disk.queue(0, 2, disk.Request(kind: disk.READ, sector: 1, address: at(1)))?, @disk.queue(0, 3, disk.Request(kind: disk.READ, sector: 2, address: at(2)))?,
    bus.notify(), virtio.done(0, 3), bus.notify(), probe.pause(50), probe.read(virtio.used(0) + 2, width: 2),
    @disk.queue(0, 4, disk.Request(kind: disk.READ, sector: 3, address: at(3)))?, probe.write(bus.register(1, 24576), 0, width: 4), virtio.done(0, 4),
    @[probe.match_bytes(at(index), data[index * 512..index * 512 + 512]) for index in range(4)], probe.read(bus.register(1, 24576), width: 2),
    probe.read(bus.register(1, 8192), width: 1),
  ], machine: machine())
}

proc msix(kit: guest.Kit) -> Result[Str] {
  let _ = filled(kit)?
  let read = disk.Request(kind: disk.READ)
  guest.play(kit, [
    probe.read(bus.space(1, offset: bus.MSIX), width: 4), @bus.start(), bus.pending(1), probe.read(bus.register(1, 32768 + 28)),
    @bus.perform(1, read)?, probe.irq_wait(vector: VECTOR),
    probe.say("masked"), bus.mask(1, 1, true), @bus.perform(2, read)?, probe.pause(20), probe.irq_count(vector: VECTOR), bus.pending(1), bus.mask(1, 1, false),
    probe.irq_wait(vector: VECTOR, count: 2), bus.pending(1),
    probe.say("function masked"), bus.control(1, true, masked: true), @bus.perform(3, read)?, probe.pause(20), probe.irq_count(vector: VECTOR), bus.pending(1),
    bus.control(1, true), probe.irq_wait(vector: VECTOR, count: 3),
    probe.say("moved"), bus.mask(1, 1, true), @bus.message(1, 1, VECTOR + 4), @bus.perform(4, read)?, probe.irq_wait(vector: VECTOR + 4), probe.irq_count(vector: VECTOR),
    probe.say("vectors"), probe.write(bus.register(1, 16), 9, width: 2), probe.read(bus.register(1, 16), width: 2),
    probe.write(bus.register(1, 26), 9, width: 2), probe.read(bus.register(1, 26), width: 2), @bus.perform(5, read)?, probe.pause(20),
    probe.irq_count(vector: VECTOR), probe.irq_count(vector: VECTOR + 4), probe.read(bus.space(1, offset: bus.MSIX + 2), width: 2),
  ], machine: machine())
}

proc reads(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let shown = guest.play(kit, [
    @bus.open(1), probe.read(bus.register(1, 16384), width: 4), probe.write(bus.register(1, 0), 0), probe.read(bus.register(1, 4)),
    probe.write(bus.register(1, 0), 1), probe.read(bus.register(1, 4)), @bus.start(), @bus.perform(1, disk.Request(kind: disk.READ, length: SECTORS * 512))?,
    @bus.perform(2, disk.Request(kind: disk.READ, sector: 11, address: at(1)))?, probe.match_bytes(at(0), data), probe.match_bytes(at(1), data[5632..6144]),
    @bus.perform(3, disk.Request(kind: disk.READ, sector: SECTORS, address: at(2)))?,
  ], machine: machine())?
  Ok(f"{shown}\n{same(kit, data)?}")
}

proc writes(kit: guest.Kit) -> Result[Str] {
  let before = filled(kit)?
  let fresh = guest.nonce(length: 4096)?
  let shown = guest.play(kit, [
    probe.copy(at(0), fresh), @bus.start(), @bus.perform(1, disk.Request(kind: disk.WRITE, sector: 9, length: 4096))?,
    @bus.perform(2, disk.Request(kind: disk.READ, sector: 8, address: at(1), length: 5120))?,
    probe.match_bytes(at(1), bytes.concat([before[4096..4608], fresh, before[8704..9216]])),
  ], machine: machine())?
  Ok(f"{shown}\n{same(kit, bytes.concat([before[..4608], fresh, before[8704..]]))?}")
}

proc flush(kit: guest.Kit) -> Result[Str] {
  let before = filled(kit)?
  let fresh = guest.nonce(length: 512)?
  let shown = guest.play(kit, [
    @bus.open(1), probe.write(bus.register(1, 0), 0), probe.read(bus.register(1, 4)), probe.copy(at(0), fresh), @bus.start(features: 512),
    @bus.perform(1, disk.Request(kind: disk.WRITE, sector: 2))?, @bus.perform(2, disk.Request(kind: disk.FLUSH))?,
  ], machine: machine(cache: "Writeback"))?
  Ok(f"{shown}\n{same(kit, bytes.concat([before[..1024], fresh, before[1536..]]))?}")
}

# Captured with registers that were moved, and with the registers off. Each
# round writes its own snapshot names: a legacy create refuses to replace an
# existing pair before mutating it (docs/lanes.md), and the transcript never
# names the files.
proc moved(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let shown = collect {
    for on in [true, false] {
      let name = if on { "on" } else { "off" }
      let description = machine()
      let running = capture.begin(kit, [
        @bus.open(1), bus.decode(1, false), @place(ELSEWHERE), bus.decode(1, true), @bus.start(), @bus.perform(1, disk.Request(kind: disk.READ))?, bus.decode(1, on),
        @capture.point(), probe.dump(bus.space(1), 64), probe.dump(bus.space(1, offset: bus.MSIX), 12), bus.decode(1, true), probe.read(ELSEWHERE + 20, width: 1),
        @bus.perform(2, disk.Request(kind: disk.READ, sector: 7, address: at(1)))?, probe.match_bytes(at(1), data[3584..4096]), probe.irq_wait(vector: VECTOR, count: 2),
        bus.decode(1, false), @place(ELSEWHERE + 524288), bus.decode(1, true), @bus.open(1), bus.state(1),
        @bus.perform(3, disk.Request(kind: disk.READ, sector: 8, address: at(2)))?, probe.match_bytes(at(2), data[4096..4608]), probe.read(ELSEWHERE + 20, width: 1),
      ], machine: description)?
      let lines = session.play(running, [guest.suspend(), guest.snapshot(state: f"state-{name}", memory: f"memory-{name}")])
      session.close(running)
      let taken = lines?
      let resumed = capture.resume(kit, load: guest.restore(state: f"state-{name}", memory: f"memory-{name}"), words: if description.pci { ["--enable-pci"] } else { [] })?
      yield [@taken, resumed].join("\n")
    }
  }
  Ok(shown.join("\n"))
}

proc override(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let other = filled(kit, name: "copy")?
  let fresh = guest.nonce(length: 512)?
  let taken = capture.take(kit, [
    probe.copy(at(2), fresh), @bus.start(), @bus.perform(1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), data[..512]), @capture.point(),
    @bus.perform(2, disk.Request(kind: disk.READ, sector: 1, address: at(1)))?, probe.match_bytes(at(1), other[512..1024]),
    @bus.perform(3, disk.Request(kind: disk.WRITE, sector: 2, address: at(2)))?,
  ], machine: machine())?
  let shown = capture.resume(kit, words: ["--enable-pci"], more: [session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"copy\"}")])?
  let written = (kit.dir / "copy").read_bytes()? == bytes.concat([other[..1024], fresh, other[1536..]])
  Ok([taken, shown, same(kit, data)?, f"copy written {written}"].join("\n"))
}

# Captured while a message waits behind its mask.
proc restored(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  capture.cycle(kit, [
    @bus.start(), @bus.perform(1, disk.Request(kind: disk.READ))?, probe.irq_wait(vector: VECTOR), bus.mask(1, 1, true),
    @bus.perform(2, disk.Request(kind: disk.READ, sector: 1, address: at(1)))?, probe.pause(20), bus.pending(1), @capture.point(),
    probe.read(bus.space(0)), @bus.by_port(1), bus.state(1), probe.read(bus.register(1, 24), width: 2), probe.read(bus.register(1, 28), width: 2),
    probe.irq_count(vector: VECTOR), bus.pending(1), bus.mask(1, 1, false), probe.irq_wait(vector: VECTOR, count: 2), bus.pending(1),
    @bus.perform(3, disk.Request(kind: disk.READ, sector: 2, address: at(2)))?, probe.irq_wait(vector: VECTOR, count: 3),
    @[probe.match_bytes(at(index), data[index * 512..index * 512 + 512]) for index in range(3)],
    @bus.start(), @bus.perform(1, disk.Request(kind: disk.READ, sector: 3))?, probe.match_bytes(at(0), data[1536..2048]),
  ], machine: machine())
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "root" => root(kit)
    "disabled" => disabled(kit)
    "bar-relocate" => relocate(kit)
    "bar-snapshot" => moved(kit)
    "drive-override" => override(kit)
    "restore" => restored(kit)
    "bar-refuse" => refuse(kit)
    "queue-immutable" => immutable(kit)
    "notifications" => notifications(kit)
    "msix" => msix(kit)
    "store-read" => reads(kit)
    "store-write" => writes(kit)
    "store-flush" => flush(kit)
    else => fail f"no case PCI/{name}"
  }
}
