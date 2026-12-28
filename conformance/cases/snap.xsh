##! Snapshots: what they hold, what their files are and how they are controlled.

use capture
use disk
use guest
use probe
use session
use publication
use unit
use virtio

const SMALL = 64
const PAGE = 4096
const IOAPIC = 4273995776
const LAPIC = 4276092928

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

proc filled(kit: guest.Kit, name = "disk") -> Result[Bytes] {
  let data = guest.nonce(length: 32768)?
  (kit.dir / name).write(data)
  Ok(data)
}

pure read(sector: Int, place: Int) -> disk.Request { disk.Request(kind: disk.READ, sector:, address: at(place)) }

pure write(sector: Int, place: Int) -> disk.Request { disk.Request(kind: disk.WRITE, sector:, address: at(place)) }

# Processor state.

proc processor(kit: guest.Kit) -> Result[Str] {
  let registers = [372, 373, 374, 631, 3221225601, 3221225602, 3221225604, 3221225730, 3221225731]
  let values = [16, 1311768467463790320, 1311768467463794416, 506381209866536711, 6755464873443328, 1311768467463798512, 263, 81985529216486895, 7]
  let shown = [probe.rdmsr(register) for register in registers]
  capture.cycle(kit, [
    probe.start_cpu(1), @[probe.wrmsr(registers[index], values[index]) for index in range(registers.len())], @shown, probe.tsc(at(0)), probe.cpuid(0), probe.cpuid(7),
    @capture.point(), @shown, probe.tsc(at(0) + 8), probe.ordered(at(0), at(0) + 8), probe.cpuid(0), probe.cpuid(7), probe.processor(),
    probe.run_cpu(1, at(1), 1000), probe.wait_memory(at(1), 1000, width: 8),
  ], machine: guest.Machine(vcpus: 2))
}

proc interrupts(kit: guest.Kit) -> Result[Str] {
  let _ = filled(kit)?
  let route = [probe.write(IOAPIC, 26), probe.read(IOAPIC + 16), probe.write(IOAPIC, 27), probe.read(IOAPIC + 16)]
  let local = [probe.read(LAPIC + 128), probe.read(LAPIC + 240), probe.read(LAPIC + 32)]
  capture.cycle(kit, [
    @virtio.start(0), @disk.perform(0, 1, read(0, 0))?, probe.irq_wait(), probe.write(LAPIC + 128, 16), @route, @local, probe.irq_clear(),
    # One request finishes while its line has no route.
    probe.write(IOAPIC, 26), probe.write(IOAPIC + 16, 65536 + probe.VECTOR), @disk.perform(0, 2, read(1, 1))?, @capture.point(),
    probe.irq_count(), @local, probe.route(5), @route, virtio.put(0, 100, 1), @disk.perform(0, 3, read(2, 2))?, probe.irq_wait(), virtio.get(0, 96),
  ], machine: disk.machine())
}

# Captured twice: with both timers periodic, and with one shot still to come.
proc timers(kit: guest.Kit) -> Result[Str] {
  let ticking = probe.VECTOR + 1
  let once = probe.VECTOR + 2
  let taken = capture.take(kit, [
    probe.route(0), probe.port_out(67, 52), probe.port_out(64, 0), probe.port_out(64, 16), probe.irq_wait(count: 3), probe.timer(2000000, vector: ticking, periodic: true),
    probe.irq_wait(count: 3, vector: ticking), @capture.point(), probe.irq_clear(), probe.irq_wait(count: 20), probe.irq_clear(vector: ticking),
    probe.irq_wait(count: 20, vector: ticking), probe.timer(300000000, vector: once), @capture.point(name: "again"), probe.irq_wait(vector: once), probe.irq_count(vector: once),
  ])?
  let running = guest.serve(kit)?
  let lines = session.play(running, [
    guest.restore(), guest.proceed(), session.Type("x"), session.Await("again"), guest.suspend(), guest.snapshot(state: "state2", memory: "memory2"),
  ])
  session.close(running)
  Ok([taken, @lines?, capture.resume(kit, load: guest.restore(state: "state2", memory: "memory2"))?].join("\n"))
}

proc devices(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let grant = {kvm: true, network: true}
  let registers = collect { for device in range(3) { yield @[virtio.get(device, 8), virtio.get(device, 112), virtio.get(device, 96), virtio.get(device, 256)] } }
  let serial = [probe.port_in(probe.COM1 + 1), probe.port_in(probe.COM1 + 3), probe.port_in(probe.COM1 + 7)]
  let taken = capture.take(kit, [
    @virtio.start(0), @virtio.negotiate(1), @disk.perform(0, 1, read(0, 0))?, probe.port_out(probe.COM1 + 7, 90), probe.port_out(probe.COM1 + 1, 5), @registers, @serial,
    @capture.point(), @registers, @serial, @disk.perform(0, 2, read(3, 1))?, probe.match_bytes(at(1), data[1536..2048]), probe.irq_wait(count: 2), virtio.put(0, 112, 0),
    @virtio.start(0), @disk.perform(0, 1, read(4, 2))?, probe.match_bytes(at(2), data[2048..2560]),
  ], machine: guest.Machine(disks: [guest.Disk()], tap: "tap0", vsock: true), allowance: grant)?
  Ok(f"{taken}\n{capture.resume(kit, allowance: grant)?}")
}

# Files that cannot be a snapshot.

proc loads(kit: guest.Kit, name: Str) -> Result[Str] {
  let running = guest.serve(kit)?
  defer session.close(running)?
  let lines = session.play(running, [guest.restore(), session.change("/vm", "{\"state\":\"Resumed\"}")])
  Ok(f"{name}: {match lines { Ok(shown) => if "204" in shown[0] and "204" in shown[1] { "accepted" } else { "refused" }, Err(_) => "refused" }}")
}

type Broken = {name: Str, data: Bytes}

proc altered_states(kit: guest.Kit, variants: List[Broken]) -> Result[Str] {
  let whole = (kit.dir / "state").read_bytes()?
  let lines = collect {
    yield loads(kit, "control")?
    for variant in variants {
      (kit.dir / "state").write(variant.data)
      yield loads(kit, variant.name)?
    }
    (kit.dir / "state").write(whole)
    yield loads(kit, "control again")?
  }
  Ok(lines.join("\n"))
}

pure flipped(data: Bytes, index: Int) -> Result[Bytes] {
  Ok(bytes.concat([data[..index], bytes.from_ints([((bytes.read_le(data, 1, index) ?? 0) + 1) % 256])?, data[index + 1..]]))
}

proc state_file(kit: guest.Kit, name: Str) -> Result[Str] {
  let taken = capture.take(kit, [@capture.point(), probe.say("resumed")])?
  let whole = (kit.dir / "state").read_bytes()?
  let length = whole.len()
  let variants = if name == "codec" {
    [Broken(name: f"byte {part} of 8", data: flipped(whole, length * part / 8)?) for part in range(8)] + [Broken(name: "last byte", data: flipped(whole, length - 1)?)]
  } else {
    [
      Broken(name: "empty", data: b""), Broken(name: "one byte", data: whole[..1]), Broken(name: "half", data: whole[..length / 2]),
      Broken(name: "all but one", data: whole[..length - 1]), Broken(name: "zeros", data: bytes.zero(length)?), Broken(name: "text", data: b"{}"),
    ]
  }
  Ok(f"{taken}\n{altered_states(kit, variants)?}")
}

# States that the candidate's own encoder wrote with one thing changed.
proc edited(kit: guest.Kit, change: Str) -> Result[Str] {
  let taken = capture.take(kit, [@capture.point(), probe.say("resumed")])?
  let names = unit.evaluate(kit, "state", words: [change])?.trim().lines()
  let variants = [Broken(name: names[index], data: (kit.dir / f"state.{index}").read_bytes()?) for index in range(names.len())]
  Ok(f"{taken}\n{altered_states(kit, variants)?}")
}

# Memory files.

const MARKS = [16777216, 20971520, 25165824, 33554432]

proc full(kit: guest.Kit) -> Result[Str] {
  let secret = guest.nonce(length: PAGE)?
  let taken = capture.take(kit, [probe.copy(MARKS[2], secret), probe.pattern(MARKS[3], 1048576, 7), @capture.point(), probe.match_bytes(MARKS[2], secret), probe.check_pattern(MARKS[3], 1048576, 7)],
    machine: guest.Machine(memory: SMALL))?
  let memory = (kit.dir / "memory").read_bytes()?
  let shown = capture.resume(kit)?
  Ok([taken, f"size {memory.len()}", f"content at its address {memory[MARKS[2]..MARKS[2] + PAGE] == secret}", shown].join("\n"))
}

type Round = {count: Int, changes: Bytes}

# Captures a machine fully, lets it go on to its next point and captures the difference.
proc difference(kit: guest.Kit, operations: List[probe.Op], machine: guest.Machine) -> Result[List[Str]] {
  let running = capture.begin(kit, operations, machine:)?
  let lines = session.play(running, [
    guest.suspend(), guest.snapshot(), guest.proceed(), session.Type("x"), session.Await("again"), guest.suspend(), guest.snapshot(kind: "Diff", state: "state2", memory: "changes"),
  ])
  session.close(running)
  lines
}

proc round(kit: guest.Kit) -> Result[Round] {
  let count = capture.merge(kit.dir / "memory", kit.dir / "changes", kit.dir / "memory2")?
  Ok(Round(count:, changes: (kit.dir / "changes").read_bytes()?))
}

pure present(changes: Bytes, address: Int) -> Result[Str] { Ok(if changes[address..address + PAGE] == bytes.zero(PAGE)? { "absent" } else { "present" }) }

proc dirty(kit: guest.Kit) -> Result[Str] {
  let taken = difference(kit, [
    @[probe.pattern(mark, 8192, 1) for mark in MARKS], @capture.point(), probe.pattern(MARKS[1], 1, 2), probe.pattern(MARKS[2] + PAGE, PAGE, 3), @capture.point(name: "again"),
    probe.check_pattern(MARKS[0], 8192, 1), probe.check_pattern(MARKS[1], 8, 2), probe.check_pattern(MARKS[1] + 8, 8184, 1), probe.check_pattern(MARKS[2], PAGE, 1),
    probe.check_pattern(MARKS[2] + PAGE, PAGE, 3), probe.check_pattern(MARKS[3], 8192, 1),
  ], guest.Machine(memory: SMALL, dirty: true))?
  let after = round(kit)?
  let places = [MARKS[0], MARKS[1], MARKS[1] + PAGE, MARKS[2], MARKS[2] + PAGE, MARKS[3]]
  Ok([
    @taken, @[f"{place}: {present(after.changes, place)?}" for place in places], f"few pages {after.count < 256}",
    capture.resume(kit, load: guest.restore(state: "state2", memory: "memory2"))?,
  ].join("\n"))
}

proc host_writes(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let taken = difference(kit, [
    probe.pattern(at(0), PAGE, 1), probe.pattern(at(4), PAGE, 1), @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ, length: PAGE))?, @capture.point(),
    @disk.perform(0, 2, disk.Request(kind: disk.READ, sector: 8, address: at(4), length: PAGE))?, @capture.point(name: "again"),
    probe.match_bytes(at(0), data[..PAGE]), probe.match_bytes(at(4), data[PAGE..2 * PAGE]), virtio.entry(0, 2),
  ], guest.Machine(memory: SMALL, dirty: true, disks: [guest.Disk()]))?
  let after = round(kit)?
  Ok([
    @taken, f"first buffer {present(after.changes, at(0))?}", f"second buffer {present(after.changes, at(4))?}", f"used ring {present(after.changes, virtio.used(0))?}",
    capture.resume(kit, load: guest.restore(state: "state2", memory: "memory2"))?,
  ].join("\n"))
}

proc differences(kit: guest.Kit) -> Result[Str] {
  # Without dirty tracking a difference may hold more pages, but never too few.
  let shown = collect {
    for tracked in [true, false] {
      let taken = difference(kit, [
        probe.pattern(MARKS[0], 8192, 1), @capture.point(), probe.pattern(MARKS[1], 8192, 2), @capture.point(name: "again"), probe.check_pattern(MARKS[0], 8192, 1),
        probe.check_pattern(MARKS[1], 8192, 2),
      ], guest.Machine(memory: SMALL, dirty: tracked))?
      let after = round(kit)?
      yield [f"tracked {tracked}", @taken, f"size {after.changes.len()}", present(after.changes, MARKS[1])?, capture.resume(kit, load: guest.restore(state: "state2", memory: "memory2"))?].join("\n")
      # Both kinds of snapshot go to new files in the next round.
      for name in ["state", "memory", "state2", "changes", "memory2"] { (kit.dir / name).remove() }
    }
  }
  Ok(shown.join("\n"))
}

proc file_memory(kit: guest.Kit) -> Result[Str] {
  let taken = capture.take(kit, [probe.pattern(MARKS[2], 65536, 1), @capture.point(), probe.check_pattern(MARKS[2], 65536, 1), probe.pattern(MARKS[2], 65536, 2), probe.check_pattern(MARKS[2], 65536, 2)],
    machine: guest.Machine(memory: SMALL))?
  let before = hash.sha256(kit.dir / "memory")?
  let state = hash.sha256(kit.dir / "state")?
  (kit.dir / "memory").chmod(0o400)
  let shown = [capture.resume(kit)? for _ in range(2)]
  Ok([taken, @shown, f"memory file unchanged {hash.sha256(kit.dir / "memory")? == before}", f"state file unchanged {hash.sha256(kit.dir / "state")? == state}"].join("\n"))
}

proc flush(kit: guest.Kit) -> Result[Str] {
  let before = filled(kit)?
  let fresh = guest.nonce(length: 512)?
  let running = capture.begin(kit, [probe.copy(at(0), fresh), @virtio.start(0, features: 512), @disk.perform(0, 1, write(5, 0))?, @capture.point()],
    machine: guest.Machine(disks: [guest.Disk(cache: "Writeback")]))?
  let lines = session.play(running, [guest.suspend(), guest.snapshot(), session.Interrupt("KILL"), session.Finish(3000)])
  session.close(running)
  Ok(f"{(lines?).join("\n")}\nfile as expected {(kit.dir / "disk").read_bytes()? == bytes.concat([before[..2560], fresh, before[3072..]])}")
}

proc copies(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  # Each copy writes the bytes it receives on its serial port to the disk.
  let taken = capture.take(kit, [@virtio.start(0), @disk.perform(0, 1, read(0, 0))?, @capture.point(), probe.say("go"), probe.serial_read(), @disk.perform(0, 2, write(1, 0))?],
    machine: disk.machine())?
  let runs = ["one", "two"] |> par-map(jobs: 2) { |name|
    let own = {...kit, dir: kit.dir / name}
    own.dir.mkdir()
    for file in ["state", "memory", "disk"] { (kit.dir / file).copy(to: own.dir / file) }
    let shown = capture.resume(own, more: [session.Type("y")])?
    f"{shown}\ndisk changed {(own.dir / "disk").read_bytes()? == bytes.concat([data[..512], data[..512], data[1024..]])}"
  } |> collect
  Ok([taken, @runs, f"original unchanged {(kit.dir / "disk").read_bytes()? == data}"].join("\n"))
}

proc memory_file(kit: guest.Kit, name: Str) -> Result[Str] {
  let taken = capture.take(kit, [@capture.point(), probe.say("resumed")], machine: guest.Machine(memory: SMALL))?
  let whole = (kit.dir / "memory").read_bytes()?
  let lines = collect {
    yield loads(kit, "control")?
    if name == "missing" {
      (kit.dir / "memory").remove()
      yield loads(kit, "no file")?
      (kit.dir / "memory").mkdir()
      yield loads(kit, "directory")?
      (kit.dir / "memory").remove()
    } else {
      for {name, length} in [{name: "empty", length: 0}, {name: "one page", length: PAGE}, {name: "a page less", length: whole.len() - PAGE}, {name: "a byte less", length: whole.len() - 1}] {
        (kit.dir / "memory").write(whole[..length])
        yield loads(kit, name)?
      }
    }
    (kit.dir / "memory").write(whole)
    yield loads(kit, "control again")?
  }
  Ok(f"{taken}\n{lines.join("\n")}")
}

# Ends the monitor while it replaces a snapshot from a different guest.
# Each file must then be absent or whole, and the state must not come first. Every
# other attempt replaces a pair, of which nothing may be missing at any time.
proc crash(kit: guest.Kit) -> Result[Str] {
  let prior = capture.begin(kit, [probe.pattern(MARKS[2], 1048576, 2), @capture.point(), probe.check_pattern(MARKS[2], 1048576, 2)])?
  let saved = session.play(prior, [guest.suspend(), guest.snapshot(state: "oldstate", memory: "oldmemory")])
  session.close(prior)
  fail "cannot establish prior snapshot" unless saved? == ["PATCH /vm: 204", "PUT /snapshot/create: 204"]
  let old = publication.Pair(state: hash.sha256(kit.dir / "oldstate")?.hex(), memory: hash.sha256(kit.dir / "oldmemory")?.hex())
  let taken = capture.begin(kit, [probe.pattern(MARKS[2], 1048576, 1), @capture.point(), probe.check_pattern(MARKS[2], 1048576, 1)])?
  let lines = session.play(taken, [guest.suspend(), guest.snapshot()])
  session.close(taken)
  let memory = hash.sha256(kit.dir / "memory")?
  fail "indistinguishable generations" if old.memory == memory.hex() or old.state == hash.sha256(kit.dir / "state")?.hex()
  let torn = collect {
    for attempt in range(15) {
      let delay = attempt * 20
      let running = guest.serve(kit)?
      let restored = session.play(running, [guest.restore()])
      if (restored ?? []) != ["PUT /snapshot/load: 204"] {
        session.close(running)
        fail f"crash trial {attempt} could not restore the target: {(restored?).join(", ")}"
      }
      let monitor = session.monitor(running)?
      let replaces = attempt % 2 == 1
      for name in ["state", "memory"] {
        (kit.dir / f"{name}2").remove(missing_ok: true)
        if replaces { (kit.dir / f"old{name}").copy(to: kit.dir / f"{name}2") }
      }
      let request = session.ask(running, guest.snapshot(state: "state2", memory: "memory2"))?
      time.sleep(time.millis(delay))
      process.kill(monitor, "KILL")
      let _ = session.finished(running, 3000)?
      unix.close_fd(request)
      session.close(running)
      let state = digest(kit.dir / "state2")?
      let ram = digest(kit.dir / "memory2")?
      if !publication.whole(state, ram, memory.hex(), if replaces { old } else { null }) { yield f"{delay}: torn snapshot" }
      if state != null and ram != null { yield @unloadable(kit, delay)? }
    }
  }
  # Start the uninterrupted replacement with the old pair regardless of when
  # the last monitor stopped.
  for name in ["state", "memory"] {
    let target = kit.dir / f"{name}2"
    target.remove(missing_ok: true)
    (kit.dir / f"old{name}").copy(to: target)
  }
  let running = guest.serve(kit)?
  let last = session.play(running, [guest.restore(), guest.snapshot(state: "state2", memory: "memory2")])
  session.close(running)
  let completion = last?
  fail f"replacement failed: {completion.join(", ")}" unless completion == ["PUT /snapshot/load: 204", "PUT /snapshot/create: 204"]
  let current = publication.Pair(state: hash.sha256(kit.dir / "state2")?.hex(), memory: hash.sha256(kit.dir / "memory2")?.hex())
  fail "completed replacement did not publish the new pair" unless publication.replaced(current, old, memory.hex())
  Ok([@lines?, @completion, @unloadable(kit, 0)?, if torn.is_empty() { "whole or absent" } else { "torn" }, f"first snapshot unchanged {hash.sha256(kit.dir / "memory")? == memory}", capture.resume(kit)?].join("\n"))
}

proc digest(file: Path) -> Result[Str?] {
  Ok(if file.exists()? { hash.sha256(file)?.hex() } else { null })
}

proc unloadable(kit: guest.Kit, delay: Int) -> Result[List[Str]] {
  let running = guest.serve(kit)?
  defer session.close(running)?
  let lines = session.play(running, [guest.restore(state: "state2", memory: "memory2")])?
  Ok(if "204" in lines[0] { [] } else { [f"{delay}: {lines[0]}"] })
}

# Control.

proc paused(kit: guest.Kit) -> Result[Str] {
  let running = capture.begin(kit, [@capture.point(), probe.say("moved"), probe.serial_read(), probe.say("on")])?
  guest.perform(running, [
    guest.suspend(), session.get("/"), session.Type("x"), session.Absent("moved"), guest.suspend(), session.get("/"), guest.proceed(), session.Await("moved"), session.get("/"),
    session.Type("y"),
  ])
}

proc resumed(kit: guest.Kit) -> Result[Str] {
  let running = capture.begin(kit, [@capture.point(), probe.tsc(at(0)), probe.pause(20), probe.tsc(at(0) + 8), probe.ordered(at(0), at(0) + 8), probe.say("moved"), probe.serial_read()],
    machine: guest.Machine(vcpus: 2))?
  guest.perform(running, [
    guest.proceed(), guest.suspend(), session.Sleep(200), guest.proceed(), session.Type("x"), session.Await("moved"), guest.suspend(), guest.proceed(), guest.proceed(), session.get("/"), session.Type("y"),
  ])
}

proc created(kit: guest.Kit) -> Result[Str] {
  let running = capture.begin(kit, [@capture.point(), probe.say("moved")])?
  (kit.dir / "old").write("old")
  let shown = guest.perform(running, [
    guest.snapshot(), guest.suspend(), guest.snapshot(memory: "absent/memory"), guest.snapshot(state: "absent/state", memory: "other"), guest.snapshot(kind: "Partial"),
    session.put("/snapshot/create", "{\"snapshot_path\":\"state\"}"), guest.snapshot(state: "old"), session.get("/"), guest.proceed(), session.Type("x"),
  ])?
  let resumed = capture.resume(kit, load: guest.restore(state: "old"))?
  Ok([shown, f"memory {(kit.dir / "memory").metadata()?.size}", resumed].join("\n"))
}

proc loaded(kit: guest.Kit) -> Result[Str] {
  let taken = capture.take(kit, [@capture.point(), probe.say("resumed")], machine: guest.Machine(vcpus: 2, memory: SMALL))?
  let waiting = guest.perform(guest.serve(kit)?, [
    guest.restore(more: ",\"enable_diff_snapshots\":false,\"resume_vm\":false"), session.get("/"), session.Type("x"), session.Absent("resumed"), guest.proceed(), session.Await("resumed"),
  ])?
  let at_once = guest.perform(guest.serve(kit)?, [guest.restore(more: ",\"resume_vm\":true"), session.Type("x"), session.Await("resumed")])?
  let configured = guest.serve(kit)?
  let refused = session.play(configured, [session.put("/machine-config", guest.machine_body(guest.Machine())), guest.restore()])?
  session.close(configured)
  Ok([taken, waiting, at_once, @refused].join("\n"))
}

proc override(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let other = filled(kit, name: "copy")?
  let fresh = guest.nonce(length: 512)?
  let taken = capture.take(kit, [
    probe.copy(at(2), fresh), @virtio.start(0), @disk.perform(0, 1, read(0, 0))?, probe.match_bytes(at(0), data[..512]), @capture.point(),
    @disk.perform(0, 2, read(1, 1))?, probe.match_bytes(at(1), other[512..1024]), @disk.perform(0, 3, write(2, 2))?,
  ], machine: disk.machine())?
  let shown = capture.resume(kit, more: [session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"copy\"}")])?
  Ok([
    taken, shown, f"original unchanged {(kit.dir / "disk").read_bytes()? == data}",
    f"copy written {(kit.dir / "copy").read_bytes()? == bytes.concat([other[..1024], fresh, other[1536..]])}",
  ].join("\n"))
}

proc repeated(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let generations = collect {
    for index in range(1, 4) {
      yield @capture.point()
      yield probe.add(at(9))
      yield probe.read(at(9), width: 8)
      yield @disk.perform(0, index + 1, read(index, index))?
      yield probe.match_bytes(at(index), data[index * 512..index * 512 + 512])
    }
  }
  var lines = [capture.take(kit, [@virtio.start(0), @disk.perform(0, 1, read(0, 0))?, @generations, @capture.point()], machine: disk.machine())?]
  for generation in range(3) {
    let running = guest.serve(kit)?
    # The memory file of a running guest stays as it is; the next one is new.
    let before = if generation == 0 { "" } else { f"{generation}" }
    let load = guest.restore(state: f"state{before}", memory: f"memory{before}")
    let shown = session.play(running, [
      load, guest.proceed(), session.Type("x"), session.Await("ready"), guest.suspend(), guest.snapshot(state: f"state{generation + 1}", memory: f"memory{generation + 1}"),
    ])
    let report = guest.report(session.console(running)?)
    session.close(running)
    lines += [f"generation {generation}", @shown?, report]
  }
  Ok(lines.join("\n"))
}

proc quiescence(kit: guest.Kit) -> Result[Str] {
  let data = filled(kit)?
  let count = 60
  let requests = collect {
    for index in range(1, count + 1) {
      yield @disk.queue(0, index, if index % 2 == 0 { write(index % 32 + 32, index % 32) } else { read(index % 32, index % 32 + 1) })?
      yield virtio.notify(0, 0)
      yield probe.wait_same(virtio.available(0) + 2, virtio.used(0) + 2)
      yield @disk.outcome(0, index)
      yield probe.irq_wait(count: index, ms: 10000)
      yield probe.run_cpu(1, at(40), 1000)
      yield probe.pause(2)
      # The other processor takes no new work before it finished the last.
      yield probe.write(at(48), index * 1000, width: 8)
      yield probe.wait_same(at(40), at(48), width: 8, ms: 10000)
    }
  }
  # What the guest prints goes to the first monitor up to the snapshot and to the second after it.
  let running = capture.begin(kit, [probe.start_cpu(1), @virtio.start(0), probe.say("ready"), @requests, probe.pause(20), probe.irq_count(), probe.read(at(40), width: 8)],
    machine: {...disk.machine(), vcpus: 2})?
  let lines = session.play(running, [session.Sleep(60), guest.suspend(), guest.snapshot()])
  let first = session.console(running)?
  session.close(running)
  let continued = guest.serve(kit)?
  let more = session.play(continued, [guest.restore(), guest.proceed(), session.Finish(20000)])
  let second = session.console(continued)?
  session.close(continued)
  let split = "ready" in first and "end" not in first
  Ok([@lines?, @more?, f"captured in between {split}", guest.report(f"{first}{second}"), f"file size {(kit.dir / "disk").metadata()?.size == data.len()}"].join("\n"))
}

proc invalid(kit: guest.Kit) -> Result[Str] {
  let taken = capture.take(kit, [@capture.point(), probe.say("resumed")])?
  let whole = "{\"snapshot_path\":\"state\",\"mem_backend\":{\"backend_type\":\"File\",\"backend_path\":\"memory\"}}"
  let bodies = [
    whole, "{}", "", whole.replace("\"state\"", with: "\"absent\""), whole.replace("\"state\"", with: "\"memory\""), whole.replace("}}", with: "},\"unknown\":1}"),
    whole.replace("File", with: "Other"), whole.replace("\"state\"", with: "3"),
  ]
  let lines = collect {
    for body in bodies {
      let running = guest.serve(kit)?
      let answer = session.play(running, [session.put("/snapshot/load", body)])
      let after = if session.finished(running, 200)? == null { session.play(running, [session.get("/")]) } else { Ok(["ended"]) }
      session.close(running)
      yield @[@answer?, @after?]
    }
  }
  Ok(f"{taken}\n{lines.join("\n")}")
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "codec" => state_file(kit, name)
    "truncated" => state_file(kit, name)
    "cpu" => processor(kit)
    "interrupt" => interrupts(kit)
    "timer" => timers(kit)
    "devices" => devices(kit)
    "incompatible-cpu" => edited(kit, name)
    "incompatible-abi" => edited(kit, name)
    "version" => edited(kit, name)
    "unknown" => edited(kit, name)
    "dirty" => dirty(kit)
    "host-writes" => host_writes(kit)
    "full" => full(kit)
    "diff" => differences(kit)
    "file-memory" => file_memory(kit)
    "flush" => flush(kit)
    "writable-copies" => copies(kit)
    "missing-memory" => memory_file(kit, "missing")
    "truncated-memory" => memory_file(kit, "truncated")
    "crash" => crash(kit)
    "pause" => paused(kit)
    "resume" => resumed(kit)
    "create" => created(kit)
    "load" => loaded(kit)
    "override" => override(kit)
    "repeated" => repeated(kit)
    "quiescence" => quiescence(kit)
    "invalid" => invalid(kit)
    else => fail f"no case SNAP/{name}"
  }
}
