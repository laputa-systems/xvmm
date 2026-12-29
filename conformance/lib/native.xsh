##! Independent native snapshot publication, interruption and restart checks.

use disk
use guest
use probe
use session
use unit
use virtio

const API = "/xvmm/v1/snapshots"
const MIB = 1048576
const RAM = 64 * MIB
const DRIVE = 32768
const PATTERN = probe.SCRATCH + 65536
const ZERO = "00000000000000000000000000000000"

type Lab = {kit: guest.Kit, dir: Path}

# Where the supervisor writes a traced monitor's syscall log, outside its sandbox.
pure trace_file(vm: session.Session) -> Path { fp"{vm.dir}.run/trace.log" }

# The supervisor runs strace outside the sandbox and writes into its own run directory,
# so the subject cannot alter the evidence.
proc monitor(lab: Lab, name: Str, granted = true, trace: List[Str]? = null) -> Result[session.Session] {
  let dir = lab.kit.dir / name
  dir.mkdir()
  var prefix: List[Str] = []
  if let options = trace {
    prefix = ["/usr/bin/strace", "-f", "-y", "-s", "0", "-v", "-o", fp"{dir}.run/trace.log".display(),
      "-e", "trace=mknodat,openat,pwrite64,pwritev2,fsync,close,rename,renameat2,unlink,unlinkat,write,writev,truncate,ftruncate,bind",
      @options, "--"]
  }
  let kit = {...lab.kit, dir}
  if !granted { return guest.serve(kit) }
  session.open(kit.subject, dir, ["--api-sock", "api.sock", "--level", "Error", "--snapshot-dir", "/shared"], shared: lab.dir, prefix:)
}

pure inspect(slot: Str) -> session.Request { session.Request(method: "GET", path: f"{API}/{slot}", body: null) }

pure create(slot: Str, prior: Str? = null) -> Result[session.Request] {
  Ok(session.Request(method: "PUT", path: f"{API}/create", body: json.encode({slot, if_generation: prior})?))
}

pure load(slot: Str, gen: Str) -> Result[session.Request] {
  Ok(session.Request(method: "PUT", path: f"{API}/load", body: json.encode({slot, generation: gen})?))
}

proc answer(vm: session.Session, request: session.Request) -> Result[session.Answer] {
  guard let reply = session.attend(vm, request)? else { fail f"{vm.dir} {request.path} closed: {session.errors(vm)?}" }
  Ok(reply)
}

pure generation(reply: session.Answer) -> Result[Str] {
  fail f"expected generation, got {reply.status} {reply.body}" unless reply.status == 200
  let fields = json.decode(reply.body)?.require(Map[Str])?
  let value = fields.get("generation") ?? ""
  fail f"invalid generation response {reply.body}" unless fields.len() == 1 and rx"^[0-9a-f]{32}$".matches(value)
  Ok(value)
}

pure fault(reply: session.Answer, status: Int, code: Str) -> Result[Unit] {
  let fields = json.decode(reply.body)?.require(Map[Str])?
  fail f"expected {status} {code}, got {reply.status} {reply.body}" unless reply.status == status and fields.len() == 2 and
    fields.get("code")? == code and (fields.get("fault_message") ?? "").trim() != ""
  Ok(())
}

proc paused(vm: session.Session) -> Result[Unit] {
  let reply = answer(vm, session.Request(method: "GET", path: "/", body: null))?
  let fields = json.decode(reply.body)?.require(Map[Str])?
  fail f"expected paused, got {reply.status} {reply.body}" unless reply.status == 200 and fields.get("state")? == "Paused"
  Ok(())
}

proc restore(vm: session.Session, slot: Str, gen: Str) -> Result[Unit] {
  let reply = answer(vm, load(slot, gen)?)?
  fail f"load {slot}: {reply.status} {reply.body}" unless reply.status == 204 and reply.body == ""
  paused(vm)?
  let shown = guest.report(session.console(vm)?)
  fail f"guest continued while paused: {shown}" unless shown == ""
  Ok(())
}

type Witness = {cpu: Int, uart: Int, seed: Int, marker: Bytes, drive: Bytes, first: Int, third: Int, sector: Int, written: Int, dumped: Int}

proc prepare(kit: guest.Kit, cpu: Int, uart: Int, seed: Int) -> Result[Witness] {
  let original = guest.nonce(length: DRIVE)?
  (kit.dir / "disk").write(original)
  let sector = guest.nonce(length: 512)?
  let marker = guest.nonce(length: 512)?
  let before = [
    probe.copy(virtio.DATA, sector), probe.wrmsr(372, cpu), probe.port_out(probe.COM1 + 7, uart),
    probe.pattern(PATTERN, 4096, seed), @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.WRITE))?,
    # KVM time can advance while the original source waits through all failure rows.
    probe.say("ready"), probe.serial_read(ms: 300000),
  ]
  let extra = virtio.DATA + 12 * 65536
  let probe_disk = [@disk.perform(0, 2, disk.Request(kind: disk.READ, sector: 2, address: extra))?]
  let dumped = before.len() + 1 + probe_disk.len()
  let write = [@before, probe.serial_read(), @probe_disk, probe.dump(extra, 16), probe.copy(virtio.DATA, marker),
    @disk.perform(0, 3, disk.Request(kind: disk.WRITE, sector: 1))?]
  let first = virtio.DATA + 4 * 65536
  let second = virtio.DATA + 8 * 65536
  let read = [@write, probe.serial_read(), probe.rdmsr(372), probe.port_in(probe.COM1 + 7), probe.check_pattern(PATTERN, 4096, seed),
    @disk.perform(0, 4, disk.Request(kind: disk.READ, address: first))?]
  let last = [@read, probe.match_bytes(first, sector), @disk.perform(0, 5, disk.Request(kind: disk.READ, sector: 1, address: second))?]
  guest.prepare(kit, [@last, probe.match_bytes(second, marker), probe.say("done")])
  Ok(Witness(cpu:, uart:, seed:, marker:, drive: bytes.concat([sector, original[512..]]),
    first: before.len() - 1, third: write.len(), sector: read.len(), written: last.len(), dumped:))
}

proc boot(vm: session.Session, kit: guest.Kit, cpu: Int, uart: Int, seed: Int) -> Result[Witness] {
  let witness = prepare({...kit, dir: vm.dir}, cpu, uart, seed)?
  let machine = guest.Machine(memory: 64, disks: [guest.Disk()], vsock: true)
  let lines = session.play(vm, [@guest.configure(machine)?, session.start(), session.Await("ready"), guest.suspend()])?
  fail f"boot failed: {lines.join(", ")} {session.console(vm)?}" unless lines == [
    "PUT /machine-config: 204", "PUT /boot-source: 204", "PUT /drives/disk: 204", "PUT /vsock: 204",
    "PUT /actions: 204", "await ready: ok", "PATCH /vm: 204"]
  fail "guest disk write missing" unless (vm.dir / "disk").read_bytes()? == witness.drive
  paused(vm)?
  Ok(witness)
}

pure label(index: Int, value: Str) -> Result[Str] {
  Ok(f"{bytes.pack_be(index, 1)?.hex()}={value}")
}

proc witnesses(vm: session.Session, w: Witness, keys = "xyz", dump: Str? = null) -> Result[Unit] {
  let status = session.finished(vm, 10000)?
  let shown = guest.report(session.console(vm)?).lines()
  let expected = [
    label(w.first, bytes.from_text(keys[0..1]).hex())?, label(w.first + 1, bytes.from_text(keys[1..2]).hex())?,
    label(w.dumped, dump ?? w.drive[1024..1040].hex())?,
    label(w.third - 1, "00")?, label(w.third, bytes.from_text(keys[2..3]).hex())?,
    label(w.third + 1, bytes.pack_be(w.cpu, 4)?.hex()[2..])?, label(w.third + 2, bytes.pack_be(w.uart, 1)?.hex())?,
    label(w.third + 3, "ok")?, label(w.sector - 1, "00")?, label(w.sector, "ok")?,
    label(w.written - 1, "00")?, label(w.written, "ok")?, "done", "end",
  ]
  fail f"{vm.dir}: exit {status ?? -1} expected {expected.join(" ")} got {shown.join(" ")}" unless status == 0 and
    [line for line in shown if line in expected] == expected and shown[-2..] == ["done", "end"]
  Ok(())
}

proc proceed(vm: session.Session) -> Result[Unit] {
  let reply = answer(vm, session.Request(method: "PATCH", path: "/vm", body: "{\"state\":\"Resumed\"}"))?
  fail f"resume: {reply.status} {reply.body}" unless reply.status == 204 and reply.body == ""
  Ok(())
}

proc resume(vm: session.Session, witness: Witness) -> Result[Unit] {
  proceed(vm)?
  let _ = session.play(vm, [session.Type("xyz")])?
  witnesses(vm, witness)
}

type Image = {slot: Str, gen: Str, digest: Digest, ram: Str, disk: Str, start: Int, witness: Witness}

stream memory(file: FsFile, start: Int) -> Stream[Bytes] {
  for index in range(64) { yield file.read_at(start + index * MIB, MIB)? }
}

proc verify(lab: Lab, slot: Str, w: Witness, expected: Str? = null) -> Result[Image] {
  let path = lab.dir / slot
  let info = fs.stat(path, follow_symlinks: false)?
  fail f"unsafe {slot}" unless info.kind == "file" and info.uid == applet.current_euid() and info.nlink == 1 and info.mode.bit_and(0o7777) == 0o600
  let file = fs.open_file(path, writable: false)?
  defer file.close()
  let head = file.read_at(0, 112)?
  fail f"{slot}: manifest" unless head.len() == 112 and head[..8] == b"XVMMSNAP" and bytes.unpack_le(head, 8, offset: 8)? == 1
  let gen = head[16..32].hex()
  if let wanted = expected { fail f"{slot}: generation {gen} != {wanted}" unless gen == wanted }
  let size = bytes.unpack_le(head, 8, offset: 32)?
  fail f"{slot}: extent" unless size >= 80 and size <= 16 * MIB and bytes.unpack_le(head, 8, offset: 40)? == RAM and
    file.size()? == 112 + size + RAM + DRIVE
  let start = 112 + size
  let state = file.read_at(112, size)?
  fail f"{slot}: state digest" unless hash.sha256(bytes.concat([head[..80], state])).hex() == head[80..].hex() and
    state[..8] == b"XVMMSTAT" and bytes.unpack_le(state, 8, offset: 8)? == 1 and
    state[16..80] == bytes.from_text(hash.sha256(state[80..]).hex())
  let ram = hash.digest_stream(memory(file, start), "sha256")?.hex()
  fail f"{slot}: memory digest" unless head[48..80].hex() == ram and state[-69..] == bytes.concat([b"\x01", bytes.pack_le(64, 4)?, bytes.from_text(ram)])
  let drive = file.read_at(start + RAM, DRIVE)?
  let disk = hash.sha256(drive)
  let record = bytes.concat([bytes.pack_le(4, 4)?, b"disk", bytes.pack_le(8, 4)?, b"block-v1", bytes.pack_le(108, 4)?,
    bytes.pack_le(DRIVE, 8)?, disk.base64().base64_decode()?])
  guard let offset = state.find(record) else { fail f"{slot}: drive record" }
  fail f"{slot}: drive extent" unless drive == w.drive and state.find(record, start: offset + 1) == null
  Ok(Image(slot:, gen:, digest: hash.sha256(path)?, ram:, disk: disk.hex(), start:, witness: w))
}

proc unchanged(lab: Lab, image: Image) -> Result[Unit] {
  fail f"{image.slot} changed" unless hash.sha256(lab.dir / image.slot)? == image.digest
  Ok(())
}

proc inspected(vm: session.Session, image: Image) -> Result[Unit] {
  fail f"GET {image.slot} changed generation" unless generation(answer(vm, inspect(image.slot))?)? == image.gen
  Ok(())
}

proc captured(lab: Lab, vm: session.Session, slot: Str, w: Witness) -> Result[Image] {
  let gen = generation(answer(vm, create(slot)?)?)?
  let image = verify(lab, slot, w, expected: gen)?
  paused(vm)?
  Ok(image)
}

proc republished(lab: Lab, vm: session.Session, slot: Str, source: Image, gen: Str) -> Result[Image] {
  let image = verify(lab, slot, source.witness, expected: gen)?
  fail f"{slot}: unexpected source" unless image.ram == source.ram and image.disk == source.disk and image.gen != source.gen
  inspected(vm, image)?
  Ok(image)
}

proc restart(lab: Lab, name: Str, image: Image) -> Result[Unit] {
  let vm = monitor(lab, name)?
  defer session.close(vm)?
  inspected(vm, image)?
  restore(vm, image.slot, image.gen)?
  resume(vm, image.witness)
}

proc rejected(lab: Lab, name: Str, slot: Str, gen: Str, status: Int, code: Str) -> Result[Unit] {
  let vm = monitor(lab, name)?
  defer session.close(vm)?
  fault(answer(vm, load(slot, gen)?)?, status, code)?
  fail f"{name}: rejected load did not exit 1" unless session.finished(vm, 5000)? == 1
  Ok(())
}

proc retained(lab: Lab, fd: Int, old: Image) -> Result[Unit] {
  let dest = lab.dir / "oldcopy"
  fs.mknod(dest, "file", 0o600)
  let out = unix.open_fd(dest, write: true)?
  defer unix.close_fd(out)?
  var left = old.start + RAM + DRIVE
  while left > 0 {
    let part = unix.read_fd(fd, MIB)?
    fail "short or oversized retained snapshot" if part.is_empty() or part.len() > left
    unix.write_all_fd(out, part)
    left -= part.len()
  }
  fail "trailing retained bytes" unless unix.read_fd(fd, 1)?.is_empty()
  let copy = {...old, slot: "oldcopy"}
  unchanged(lab, copy)?
  restart(lab, "retained", copy)?
  dest.remove()
}

proc replace(lab: Lab, old: Image, b: Image) -> Result[Image] {
  let reader = monitor(lab, "reader")?
  defer session.close(reader)?
  restore(reader, old.slot, old.gen)?
  let fd = unix.open_fd(lab.dir / old.slot)?
  defer unix.close_fd(fd)?
  let writer = monitor(lab, "replace")?
  defer session.close(writer)?
  restore(writer, b.slot, b.gen)?
  let gen = generation(answer(writer, create("target", prior: old.gen)?)?)?
  fail "replacement reused generation" if gen == old.gen
  let current = republished(lab, writer, "target", b, gen)?
  resume(writer, b.witness)?
  resume(reader, old.witness)?
  retained(lab, fd, old)?
  unchanged(lab, current)?
  Ok(current)
}

proc conflicts(vm: session.Session, prior: Str) -> Result[Unit] {
  for request in [create("target")?, create("target", prior: prior)?] {
    fault(answer(vm, request)?, 409, "conflict")?
    paused(vm)?
  }
  Ok(())
}

proc invalid(lab: Lab, a: Image) -> Result[Unit] {
  let vm = monitor(lab, "invalid")?
  defer session.close(vm)?
  let extra = session.Request(method: "PUT", path: f"{API}/create", body: "{\"slot\":\"ok\",\"if_generation\":null,\"extra\":1}")
  for request in [inspect("Bad"), create("Bad")?, create("a/b")?, create("ok", prior: "nothex")?, extra,
    load(".tmp-a", a.gen)?, session.Request(method: "GET", path: API, body: null)] {
    fault(answer(vm, request)?, 400, "invalid_request")?
  }
  inspected(vm, a)
}

proc denied(lab: Lab, a: Image) -> Result[Unit] {
  let bare = monitor(lab, "bare", granted: false)?
  defer session.close(bare)?
  for request in [inspect(a.slot), create("x")?] { fault(answer(bare, request)?, 403, "denied")? }
  let vm = monitor(lab, "denied")?
  defer session.close(vm)?
  let dir = lab.dir
  let source = dir / a.slot
  (dir / "escape").symlink(to: fp"{a.slot}")
  fs.link(source, dir / "twice")
  source.copy(to: dir / "open")
  (dir / "open").chmod(0o644)
  (dir / "folder").mkdir()
  fs.mkfifo(dir / "pipe", 0o600)
  for slot in ["escape", "twice", "open", "folder", "pipe"] {
    fault(answer(vm, inspect(slot))?, 403, "denied")?
    (dir / slot).remove()
  }
  inspected(vm, a)
}

proc race(lab: Lab, a: Image, b: Image) -> Result[Unit] {
  let one = monitor(lab, "one")?
  defer session.close(one)?
  let two = monitor(lab, "two")?
  defer session.close(two)?
  restore(one, a.slot, a.gen)?
  restore(two, b.slot, b.gen)?
  let request = session.Send(create("race")?)
  let left = session.ask(one, request)?
  defer unix.close_fd(left)?
  let right = session.ask(two, request)?
  defer unix.close_fd(right)?
  guard let x = session.hear(left)? else { fail "first writer disconnected" }
  guard let y = session.hear(right)? else { fail "second writer disconnected" }
  let first = x.status == 200
  fault(if first { y } else { x }, 409, "conflict")?
  let gen = generation(if first { x } else { y })?
  let winner = republished(lab, one, "race", if first { a } else { b }, gen)?
  resume(one, a.witness)?
  resume(two, b.witness)?
  restart(lab, "winner", winner)?
  (lab.dir / "race").remove()
}

proc lost(lab: Lab, a: Image) -> Result[Unit] {
  let vm = monitor(lab, "drop")?
  defer session.close(vm)?
  restore(vm, a.slot, a.gen)?
  unix.close_fd(session.ask(vm, session.Send(create("lost")?))?)
  let deadline = time.monotonic()? + 10000000000
  while !(lab.dir / "lost").exists()? {
    fail "lost response: publication missing" if time.monotonic()? > deadline
    time.sleep(10ms)
  }
  let gen = generation(answer(vm, inspect("lost"))?)?
  let image = republished(lab, vm, "lost", a, gen)?
  paused(vm)?
  resume(vm, a.witness)?
  restart(lab, "resolved", image)?
  (lab.dir / "lost").remove()
}


proc leftovers(lab: Lab, prefix: Str) -> Result[List[Str]] {
  Ok([entry.name for entry in fs.children(lab.dir)? if entry.name.starts_with(prefix)])
}

proc clean(lab: Lab) -> Result[Unit] {
  for prefix in [".tmp-", ".vsock-"] {
    let names = leftovers(lab, prefix)?
    fail f"leaked {names.join(", ")}" unless names.is_empty()
  }
  Ok(())
}

proc damage(lab: Lab, a: Image, b: Image) -> Result[Unit] {
  let vm = monitor(lab, "damage")?
  defer session.close(vm)?
  let slot = "damaged"
  let path = lab.dir / slot
  (lab.dir / a.slot).copy(to: path)
  path.chmod(0o600)
  let file = fs.open_file(path)?
  defer file.close()
  for pos in [112, a.start, a.start + RAM, 8, 12, 0, 39] {
    let byte = file.read_at(pos, 1)?
    let next = if pos == 39 { 128 } else { (bytes.unpack_le(byte, 1)? + 1) % 256 }
    file.write_at(pos, bytes.pack_le(next, 1)?)?
    let code = if pos in [8, 12] { "incompatible" } else { "malformed" }
    fault(answer(vm, inspect(slot))?, 422, code)?
    if pos in [112, a.start, a.start + RAM, 8] { rejected(lab, f"bad-{pos}", slot, a.gen, 422, code)? }
    file.write_at(pos, byte)?
  }
  let size = file.size()?
  let tail = file.read_at(size - 1, 1)?
  file.write_at(size, b"x")?
  fault(answer(vm, inspect(slot))?, 422, "malformed")?
  file.resize(size - 1)?
  fault(answer(vm, inspect(slot))?, 422, "malformed")?
  file.write_at(size - 1, tail)?
  let codec = {...lab.kit, dir: lab.kit.dir / "codec"}
  codec.dir.mkdir()
  (codec.dir / "a").write(file.read_at(0, a.start)?)
  let other = fs.open_file(lab.dir / b.slot, writable: false)?
  defer other.close()
  (codec.dir / "b").write(other.read_at(0, b.start)?)
  let names = unit.evaluate(codec, "crash")?.lines()
  fail "missing codec variants" unless names == ["control", "memory", "drive", "mixed", "cpu", "transport"]
  for name in names {
    let prefix = (codec.dir / name).read_bytes()?
    fail f"{name}: unexpected extent offset" unless prefix.len() == a.start
    file.write_at(0, prefix)?
    let reply = answer(vm, inspect(slot))?
    match name {
      "control" => {
        unchanged(lab, {...a, slot})?
        fail "unchanged image did not verify" unless generation(reply)? == a.gen
      }
      "cpu" => {
        fail "CPUID changed inspection" unless generation(reply)? == a.gen
        rejected(lab, "cpu", slot, a.gen, 422, "incompatible")?
      }
      "transport" => {
        fail "transport changed inspection" unless generation(reply)? == a.gen
        clean(lab)?
        let staged = monitor(lab, "transport", trace: [])?
        defer session.close(staged)?
        fault(answer(staged, load(slot, a.gen)?)?, 422, "malformed")?
        fail "failed restore did not exit 1" unless session.finished(staged, 5000)? == 1
        let log = joined(trace_file(staged).read_text()?.lines())?
        fail "restore failed before device staging" unless [line for line in log if "pwritev2(" in line and "(deleted)" in line and "iov_len=32768}" in line and line.ends_with("= 32768")].len() == 1 and
          [line for line in log if "bind(" in line and ".vsock-" in line and line.ends_with("= 0")].len() == 1
        clean(lab)?
      }
      else => {
        fault(reply, 422, "malformed")?
        rejected(lab, f"inner-{name}", slot, a.gen, 422, "malformed")?
      }
    }
  }
  path.remove()
}

proc key(vm: session.Session, value: Str, index: Int, expected: Str) -> Result[Unit] {
  let _ = session.play(vm, [session.Type(value)])?
  fail f"{vm.dir}: barrier {index}" unless session.printed(vm, label(index, expected)?, ms: 3000)?
  Ok(())
}

proc suspend(vm: session.Session) -> Result[Unit] {
  let reply = answer(vm, session.Request(method: "PATCH", path: "/vm", body: "{\"state\":\"Paused\"}"))?
  fail f"suspend: {reply.status} {reply.body}" unless reply.status == 204 and reply.body == ""
  Ok(())
}

# Two concurrent restores of one generation stay independent: one restore's write
# never reaches the other's original backing, and a post-load override switches to
# its own named backing with a fresh sector marker.
proc same(lab: Lab, a: Image) -> Result[Unit] {
  let one = monitor(lab, "same-one")?
  defer session.close(one)?
  let two = monitor(lab, "same-two")?
  defer session.close(two)?
  restore(one, a.slot, a.gen)?
  restore(two, a.slot, a.gen)?
  proceed(one)?
  proceed(two)?
  key(one, "1", a.witness.first, "31")?
  key(two, "2", a.witness.first, "32")?
  # One writes the sector-one marker and stops at its third serial barrier.
  key(one, "w", a.witness.third - 1, "00")?
  # The other paused restore still holds the captured disk, so its original
  # writable backing is distinct from the one that was just written.
  suspend(two)?
  let shot = captured(lab, two, "same-check", a.witness)?
  fail "second restore changed with the first" unless shot.disk == a.disk
  (lab.dir / "same-check").remove()
  proceed(two)?
  key(two, "w", a.witness.third - 1, "00")?
  key(one, "r", a.witness.third, "72")?
  key(two, "r", a.witness.third, "72")?
  witnesses(one, a.witness, keys: "1wr")?
  witnesses(two, a.witness, keys: "2wr")?
  unchanged(lab, a)?
  let left = monitor(lab, "same-left")?
  defer session.close(left)?
  let right = monitor(lab, "same-right")?
  defer session.close(right)?
  restore(left, a.slot, a.gen)?
  restore(right, a.slot, a.gen)?
  let other = bytes.concat([a.witness.drive[..1024], guest.nonce(length: DRIVE - 1024)?])
  fail "override marker equals source" if other[1024..1040] == a.witness.drive[1024..1040]
  (right.dir / "override").write(other)
  let reply = answer(right, session.Request(method: "PATCH", path: "/drives/disk",
    body: "{\"drive_id\":\"disk\",\"path_on_host\":\"override\"}"))?
  fail f"override: {reply.status} {reply.body}" unless reply.status == 204 and reply.body == ""
  paused(left)?
  paused(right)?
  proceed(left)?
  proceed(right)?
  let _ = session.play(left, [session.Type("xyz")])?
  let _ = session.play(right, [session.Type("xyz")])?
  witnesses(left, a.witness)?
  witnesses(right, a.witness, dump: other[1024..1040].hex())?
  fail "override write missing" unless (right.dir / "override").read_bytes()? == bytes.concat([other[..512], a.witness.marker, other[1024..]])
  unchanged(lab, a)
}

proc clones(lab: Lab, a: Image, b: Image) -> Result[Unit] {
  let left = monitor(lab, "clone-a")?
  defer session.close(left)?
  let right = monitor(lab, "clone-b")?
  defer session.close(right)?
  restore(left, a.slot, a.gen)?
  restore(right, b.slot, b.gen)?
  proceed(left)?
  proceed(right)?
  key(left, "1", a.witness.first, "31")?
  key(right, "2", b.witness.first, "32")?
  key(left, "w", a.witness.third - 1, "00")?
  key(right, "w", b.witness.third - 1, "00")?
  key(left, "r", a.witness.third, "72")?
  key(right, "r", b.witness.third, "72")?
  witnesses(left, a.witness, keys: "1wr")?
  witnesses(right, b.witness, keys: "2wr")?
  unchanged(lab, a)?
  unchanged(lab, b)?
  same(lab, a)?
  let third = monitor(lab, "third")?
  defer session.close(third)?
  restore(third, a.slot, a.gen)?
  # The guest overwrites sector one on resume. Inspect its private copy first.
  let _ = captured(lab, third, "pristine", a.witness)?
  (lab.dir / "pristine").remove()
  resume(third, a.witness)
}

# -f splits a syscall when another thread reports an event before its return.
pure joined(lines: List[Str]) -> Result[List[Str]] {
  var pending: Map[Int] = {}
  var result: List[Str] = []
  for line in lines {
    let tid = line.fields()[0]
    if " <... " in line and " resumed>" in line {
      let index = pending.get(tid)?
      let halves = line.split(" resumed>", maxsplit: 1)
      fail f"unmatched strace return {line}" unless result[index].fields()[1].split("(")[0] == line.fields()[2]
      result[index] = result[index].replace(" <unfinished ...>", with: halves[1])
    } else {
      if line.ends_with(" <unfinished ...>") { pending[tid] = result.len() }
      result += [line]
    }
  }
  Ok(result)
}

enum Boundary { Stage, Open, Header, State, Ram(Int), Block, Sync, Close, Rename, Directory }
enum Injection { Kill, Io, Short }

type Call = {point: Boundary, syscall: Str, ordinal: Int}
type Publication = {old: Image?, new: Image, calls: List[Call], saved: Path}

pure prior_generation(old: Image?) -> Str? {
  if let image = old { image.gen } else { null }
}

pure rename_call(slot: Str) -> Str { if slot == "fresh" { "renameat2" } else { "rename" } }

pure points() -> List[Boundary] {
  [Stage, Open, Header, State, @[Ram(i) for i in range(64)], Block, Sync, Close, Rename, Directory]
}

pure syscall(point: Boundary, slot: Str) -> Str {
  match point {
    Stage => "mknodat"
    Open => "openat"
    Header | State | Ram(_) | Block => "pwritev2"
    Sync | Directory => "fsync"
    Close => "close"
    Rename => rename_call(slot)
  }
}

# The pinned runtime writes a staged extent with pwritev2: one vector whose
# length, the offset that follows and the flag must match the boundary, and the
# return is the bytes written.
pure write_size(point: Boundary, start: Int) -> Result[Int] {
  match point {
    Header => Ok(112)
    State => Ok(start - 112)
    Ram(_) => Ok(MIB)
    Block => Ok(DRIVE)
    else => fail "unexpected staged write"
  }
}

pure write_args(point: Boundary, start: Int) -> Result[Str] {
  let offset = match point {
    Header => 0
    State => 112
    Ram(chunk) => start + chunk * MIB
    Block => start + RAM
    else => { fail "unexpected staged write" }
  }
  Ok(f"iov_len={write_size(point, start)?}}}], 1, {offset}, RWF_NOAPPEND)")
}

# strace counts injection occurrences per tracee. Ignore the private drive's
# fsync on its deleted inode, but count it towards the writer's ordinal.
proc publication_trace(vm: session.Session, image: Image, injected: Call? = null, effect = Io) -> Result[List[Call]] {
  let log = joined(trace_file(vm).read_text()?.lines())?
  let slot = image.slot
  let stages = [line for line in log if " mknodat(" in line and "/.tmp-" in line]
  fail f"{vm.dir}: missing private disk or stage" unless stages.len() == 2
  let stage = stages[1]
  let tid = stage.fields()[0]
  let path = stage.split("\"")[1]
  let name = path.split("/")[-1]
  let target = path.replace(name, with: slot)
  fail f"invalid staging file {stage}" unless rx"^\.tmp-[0-9a-f]{32}$".matches(name) and "S_IFREG|0600" in stage
  let sequence = points()
  var calls: List[Call] = []
  var counts: Map[Int] = {}
  var started = false
  var hit = false
  for line in log {
    let fields = line.fields()
    if fields.len() < 2 { continue }
    let op = fields[1].split("(")[0]
    if (f"/{slot}\"" in line or f"/shared/{slot}>" in line) and op != "close" {
      let reading = op == "openat" and "O_RDONLY" in line and "O_CREAT" not in line and "O_TRUNC" not in line
      fail f"unexpected target mutation {line}" unless reading or (op == rename_call(slot) and path in line and target in line)
    }
    if fields[0] != tid { continue }
    counts[op] = (counts.get(op) ?? 0) + 1
    let directory = op == "fsync" and "</shared>" in line
    if !started {
      if directory {
        fail f"directory not synced before staging: {line}" unless line.ends_with("= 0")
        started = true
      }
      fail f"staging before directory sync: {line}" if name in line
      continue
    }
    if hit or (!directory and name not in line) { continue }
    guard let point = sequence.get(calls.len()) else { fail f"extra staged operation {line}" }
    let call = Call(point:, syscall: op, ordinal: counts[op])
    fail f"{slot} step {calls.len()}: {line}" unless op == syscall(point, slot)
    let fd = f"</shared/{name}>"
    match point {
      Stage => { fail f"wrong stage {line}" unless line == stage }
      Open => { fail f"wrong open {line}" unless path in line and "O_RDWR" in line }
      Header | State | Ram(_) | Block => {
        let args = write_args(point, image.start)?
        fail f"wrong extent {line}" unless fd in line and args in line
      }
      Sync | Close => { fail f"wrong staged descriptor {line}" unless fd in line }
      Rename => {
        fail f"wrong rename {line}" unless path in line and target in line and (("RENAME_NOREPLACE" in line) == (slot == "fresh"))
      }
      Directory => { fail f"wrong final directory {line}" unless directory }
    }
    calls += [call]
    if let wanted = injected {
      if point == wanted.point {
        fail f"ordinal changed at {line}" unless call == wanted
        let receipt = match effect {
          Kill => line.ends_with("= ?") and [item for item in log if item.fields()[0] == tid and "killed by SIGKILL" in item].len() == 1
          Io => "= -1 EIO" in line and "(INJECTED)" in line
          Short => line.ends_with("= 100 (INJECTED)")
        }
        fail f"missed injection {line}" unless receipt
        hit = true
        continue
      }
    }
    let success = match point {
      Open => line.ends_with(fd)
      Header | State | Ram(_) | Block => line.ends_with(f"= {write_size(point, image.start)?}")
      else => line.ends_with("= 0")
    }
    fail f"incomplete syscall {line}" unless success
  }
  fail f"{vm.dir}: incomplete trace after {calls.len()} steps" unless if injected == null { calls.len() == sequence.len() } else { hit }
  Ok(calls)
}

proc reset(lab: Lab, old: Image?, dest: Path) -> Result[Unit] {
  dest.remove()
  if let image = old {
    (lab.kit.dir / "baseline").copy(to: dest)
    dest.chmod(0o600)
    unchanged(lab, image)?
  }
  Ok(())
}

proc dry(lab: Lab, a: Image, old: Image?) -> Result[Publication] {
  let slot = if old == null { "fresh" } else { "target" }
  let vm = monitor(lab, f"dry-{slot}", trace: [])?
  defer session.close(vm)?
  restore(vm, a.slot, a.gen)?
  let gen = generation(answer(vm, create(slot, prior: prior_generation(old))?)?)?
  fail "dry publication reused generation" if gen == prior_generation(old)
  let image = republished(lab, vm, slot, a, gen)?
  let calls = publication_trace(vm, image)?
  resume(vm, a.witness)?
  let dest = lab.dir / slot
  let saved = lab.kit.dir / f"new-{slot}"
  dest.copy(to: saved)
  reset(lab, old, dest)?
  Ok(Publication(old:, new: image, calls:, saved:))
}

proc baseline(lab: Lab, pub: Publication) -> Result[Unit] {
  if let old = pub.old {
    unchanged(lab, old)?
  } else {
    fail "unexpected first publication" if (lab.dir / pub.new.slot).exists(follow_symlinks: false)?
  }
  Ok(())
}

proc inject(lab: Lab, a: Image, pub: Publication, point: Boundary, effect: Injection) -> Result[Unit] {
  let slot = pub.new.slot
  let call = [entry for entry in pub.calls if entry.point == point][0]
  let action = match effect { Io => "error=EIO", Short => "retval=100", Kill => "signal=SIGKILL" }
  let spec = f"{call.syscall}:{action}:when={call.ordinal}"
  let vm = monitor(lab, f"{slot}-{spec}", trace: ["-e", f"inject={spec}"])?
  defer session.close(vm)?
  restore(vm, a.slot, a.gen)?
  let reply = session.attend(vm, create(slot, prior: prior_generation(pub.old))?)?
  if effect == Kill {
    let status = session.finished(vm, 5000)?
    fail f"{spec} exit {status ?? -1}" unless reply == null and status == 137
  } else {
    guard let response = reply else { fail f"{spec}: lost reply" }
    if point == Directory {
      fault(response, 500, "publication_uncertain")?
    } else if effect == Short {
      fault(response, 422, "malformed")?
    } else {
      fault(response, 500, "io_error")?
    }
    paused(vm)?
  }
  let _ = publication_trace(vm, pub.new, injected: call, effect:)?
  let temps = leftovers(lab, ".tmp-")?
  if effect == Kill and point != Stage and point != Directory {
    fail f"{spec}: missing orphan" unless temps.len() == 1 and rx"^\.tmp-[0-9a-f]{32}$".matches(temps[0])
    let orphan = lab.dir / temps[0]
    let info = fs.stat(orphan, follow_symlinks: false)?
    fail f"{spec}: unsafe orphan" unless info.kind == "file" and info.mode.bit_and(0o7777) == 0o600
    let reader = monitor(lab, f"read-{slot}-{spec}")?
    defer session.close(reader)?
    fault(answer(reader, inspect(temps[0]))?, 400, "invalid_request")?
    if point == Rename {
      if let old = pub.old {
        inspected(reader, old)?
        restore(reader, slot, old.gen)?
        resume(reader, old.witness)?
      } else {
        fault(answer(reader, inspect(slot))?, 404, "absent")?
      }
    }
  } else {
    fail f"{spec}: unexpected orphan" unless temps.is_empty()
  }
  if point == Directory {
    let image = verify(lab, slot, a.witness)?
    fail f"{spec}: no new image" unless image.ram == a.ram and image.gen != prior_generation(pub.old) and image.gen != a.gen
    restart(lab, f"published-{slot}-{spec}", image)?
    reset(lab, pub.old, lab.dir / slot)?
  } else {
    baseline(lab, pub)?
    if let old = pub.old {
      let _ = verify(lab, slot, old.witness, expected: old.gen)?
      # The surviving baseline still restores and continues after the fault.
      if !(effect == Kill and point == Rename) { restart(lab, f"kept-{slot}-{spec}", old)? }
    }
  }
  if effect == Kill {
    for name in temps { (lab.dir / name).remove() }
    let listeners = leftovers(lab, ".vsock-")?
    fail f"{spec}: missing interrupted listener" unless listeners.len() == 1
    (lab.dir / listeners[0]).remove()
  } else { resume(vm, a.witness)? }
  clean(lab)
}

enum Window { BeforeRename, Unsynced, Synced, LostAck }
enum Outcome { Baseline, Published }

proc replay(lab: Lab, pub: Publication, outcome: Outcome, name: Str) -> Result[Int] {
  let dir = lab.kit.dir / f"grant-{name}"
  dir.mkdir()
  dir.chmod(0o700)
  let fresh = {...lab, dir}
  let slot = pub.new.slot
  let vm = monitor(fresh, name)?
  defer session.close(vm)?
  let expected = match outcome { Baseline => pub.old, Published => pub.new }
  if let image = expected {
    let source = match outcome { Baseline => lab.kit.dir / "baseline", Published => pub.saved }
    let file = dir / slot
    source.copy(to: file)
    file.chmod(0o600)
    let checked = verify(fresh, slot, image.witness, expected: image.gen)?
    fail f"{name}: replay changed bytes" unless checked.digest == image.digest
    inspected(vm, image)?
    restore(vm, slot, image.gen)?
    resume(vm, image.witness)?
    file.remove()
    return Ok(1)
  }
  fault(answer(vm, inspect(slot))?, 404, "absent")?
  fault(answer(vm, load(slot, pub.new.gen)?)?, 404, "absent")?
  fail f"{name}: absent load did not exit 1" unless session.finished(vm, 5000)? == 1
  Ok(0)
}

# On a filesystem with crash-atomic rename the name can lag the rename
# until the directory sync. The file data is already durable at that point.
proc power(lab: Lab, pub: Publication) -> Result[Int] {
  var resumed = 0
  var index = 0
  for event in pub.calls {
    let windows = match event.point {
      Close => [BeforeRename]
      Rename => [Unsynced]
      Directory => [Synced, LostAck]
      else => []
    }
    for window in windows {
      let outcomes = match window {
        BeforeRename => [Baseline]
        Unsynced => [Baseline, Published]
        Synced | LostAck => [Published]
      }
      for outcome in outcomes {
        resumed += replay(lab, pub, outcome, f"{pub.new.slot}-restart-{index}")?
        index += 1
      }
    }
  }
  fail "missing power loss window" unless index == 5 and resumed == (if pub.old == null { 3 } else { 5 })
  Ok(resumed)
}

## Exercises the native publication contract.
export proc crash(kit: guest.Kit) -> Result[Str, Error] {
  let lab = Lab(kit:, dir: kit.dir / "shared")
  lab.dir.mkdir()
  lab.dir.chmod(0o700)
  let left = monitor(lab, "a")?
  defer session.close(left)?
  let right = monitor(lab, "b")?
  defer session.close(right)?
  let wa = boot(left, kit, 1114113, 90, 11)?
  let wb = boot(right, kit, 2228226, 165, 22)?
  let a = captured(lab, left, "source-a", wa)?
  let b = captured(lab, right, "source-b", wb)?
  fail "indistinguishable sources" unless a.gen != b.gen and a.ram != b.ram and a.disk != b.disk and
    wa.cpu != wb.cpu and wa.uart != wb.uart and wa.seed != wb.seed and wa.marker != wb.marker and wa.drive[..512] != wb.drive[..512]
  paused(left)?
  paused(right)?
  var lines = ["source A and B paused and distinct"]

  let first = monitor(lab, "first")?
  defer session.close(first)?
  restore(first, a.slot, a.gen)?
  let gen = generation(answer(first, create("target")?)?)?
  lines += ["PUT /xvmm/v1/snapshots/create first 200"]
  let old = republished(lab, first, "target", a, gen)?
  lines += ["GET /xvmm/v1/snapshots/target first verified"]
  conflicts(first, ZERO)?
  unchanged(lab, old)?
  resume(first, wa)?
  lines += ["PUT /xvmm/v1/snapshots/create existing 409 conflict"]
  let reader = monitor(lab, "read-a")?
  defer session.close(reader)?
  restore(reader, a.slot, a.gen)?
  lines += ["PUT /xvmm/v1/snapshots/load A 204 paused"]
  resume(reader, wa)?
  lines += ["PATCH /vm 204 A cpu ram uart disk ok"]
  let current = replace(lab, old, b)?
  lines += ["PUT /xvmm/v1/snapshots/create replace 200", "GET /xvmm/v1/snapshots/target replacement verified",
    "old descriptor A cpu ram uart disk ok"]
  let second = monitor(lab, "read-b")?
  defer session.close(second)?
  restore(second, current.slot, current.gen)?
  lines += ["PUT /xvmm/v1/snapshots/load B 204 paused"]
  resume(second, wb)?
  lines += ["PATCH /vm 204 B cpu ram uart disk ok"]
  let stale = monitor(lab, "stale-create")?
  defer session.close(stale)?
  restore(stale, a.slot, a.gen)?
  conflicts(stale, old.gen)?
  unchanged(lab, current)?
  resume(stale, wa)?
  lines += ["stale create 409 conflict"]
  rejected(lab, "stale-load", "target", old.gen, 409, "conflict")?
  lines += ["stale load 409 conflict exit 1"]
  rejected(lab, "missing", "missing-slot", a.gen, 404, "absent")?
  lines += ["absent load 404 absent exit 1"]
  invalid(lab, a)?
  lines += ["invalid slot 400 invalid_request"]
  denied(lab, a)?
  lines += ["denied grants and links 403 denied"]
  race(lab, a, b)?
  lines += ["two writers one commit"]
  lost(lab, a)?
  lines += ["lost response resolved by GET"]
  damage(lab, a, b)?
  lines += ["corrupt extents and mixed images 422"]
  restart(lab, "reclaimed", current)?
  lines += ["failed restore reclaimed"]
  clones(lab, a, b)?
  lines += ["independent writable clones verified"]

  (lab.dir / current.slot).copy(to: kit.dir / "baseline")
  let pubs = [dry(lab, a, null)?, dry(lab, a, current)?]
  for pub in pubs {
    for point in [Header, Ram(32), Block, Sync, Close, Rename] { inject(lab, a, pub, point, Io)? }
    # The guest's sector nonce makes a hole observable even in otherwise zero RAM.
    for point in [Header, State, Ram(virtio.DATA / MIB), Block] { inject(lab, a, pub, point, Short)? }
  }
  lines += ["short writes sync close rename failures verified"]
  inject(lab, a, pubs[1], Directory, Io)?
  lines += ["directory sync failure 500 publication_uncertain"]
  fault(answer(left, create("fresh", prior: ZERO)?)?, 409, "conflict")?
  paused(left)?
  baseline(lab, pubs[0])?
  resume(left, wa)?
  lines += ["failed capture source resumed"]
  # A kill at rename entry covers the same durable state as one just after the
  # completed staged close, and the header kill covers the empty staged file an
  # open kill would leave. strace counts when= per tracee, and bwrap's setup and
  # the runtime loader also open and close files, so kills at those two calls
  # would end the sandbox or loader before publication starts. Close itself is
  # exercised by the injected close failure.
  for pub in pubs {
    for point in [Stage, Header, State, Ram(0), Ram(32), Ram(63), Block, Sync, Rename] { inject(lab, a, pub, point, Kill)? }
  }
  lines += ["live cuts before rename baseline"]
  for pub in pubs { inject(lab, a, pub, Directory, Kill)? }
  lines += ["live cuts after rename new"]

  let initial = power(lab, pubs[0])?
  lines += ["power loss first absent or new"]
  let replacement = power(lab, pubs[1])?
  lines += ["power loss replace old or new"]
  fail "missing durable restart" unless initial + replacement == 8
  lines += ["durable restart new", "all survivors resumed cpu ram uart disk ok"]
  unchanged(lab, a)?
  unchanged(lab, b)?
  inspected(right, a)?
  inspected(right, b)?
  paused(right)?
  let final = monitor(lab, "final")?
  defer session.close(final)?
  restore(final, a.slot, a.gen)?
  lines += ["source A and B unchanged"]
  Ok(lines.join("\n"))
}
