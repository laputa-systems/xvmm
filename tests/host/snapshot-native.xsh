use api.http
use api.routes
use contracts.errors
use contracts.machine
use devices.block.block
use devices.irq.keyboard
use devices.serial.uart
use devices.vsock.vsock
use host.kvm
use lifecycle.board
use lifecycle.bus
use lifecycle.devices
use lifecycle.events
use lifecycle.log
use memory.guest
use snapshot.control.control
use snapshot.control.transports
use snapshot.state.format
use snapshot.store.image
use snapshot.store.pair
use snapshot.store.slots

const CREATE = "/xvmm/v1/snapshots/create"
const LOAD = "/xvmm/v1/snapshots/load"

for path in [p"/dev/stdin", p"/dev/stdout", p"/dev/stderr", p"/proc/123/fd/4", p"/proc/123/task/1/fd/5",
  p"/proc/123/root/disk", p"/proc/self/cwd/disk", p"/proc/thread-self/fd/3", p"/dev/./fd/9"] {
  assert control.process_local(path)
}
for path in [p"/dev/fdisk", p"/dev/stdin-backup", p"/proc/selftest", p"dev/fd/3"] {
  assert !control.process_local(path)
}

proc rejected(path: Str, body: Str, method = "PUT") -> Result[Unit] {
  let request = http.Request(method:, path:, body: bytes.from_text(body))
  assert routes.snapshot(request) is Err(_)
  Ok(())
}

for body in ["{}", "{\"slot\":\"a\"}", "{\"slot\":\"a\",\"if_generation\":0}",
  "{\"slot\":\"a\",\"if_generation\":null,\"extra\":1}", "{\"slot\":\"a\",\"slot\":\"b\",\"if_generation\":null}",
  "{\"slot\":\"a\",\"if_generation\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}"] {
  rejected(CREATE, body)?
}
for name in ["", "A", "_x", ".tmp-a", "a/b", "a\n", "01234567890123456789012345678901234567890123456789012345678901234"] {
  assert !routes.valid_slot(name)
}
rejected(LOAD, "{\"slot\":\"base\",\"generation\":null}")?
rejected("/xvmm/v1/snapshots", "", "GET")?
rejected("/xvmm/v1/snapshots/base", "{}", "GET")?
let paused = routes.Control(id: "test", phase: routes.Paused, machine: machine.Machine())
let restore = routes.Restore("base", bytes.zero(16)?.hex())
let body = bytes.from_text(json.encode({slot: "base", generation: bytes.zero(16)?.hex()})?)
assert routes.snapshot(http.Request(method: "PUT", path: LOAD, body:))? == restore
assert routes.snapshot(http.Request(method: "PUT", path: CREATE, body: b"{\"slot\":\"base\",\"if_generation\":null}"))? == routes.Publish("base", null)
assert routes.snapshot(http.Request(method: "GET", path: "/xvmm/v1/snapshots/base", body: b""))? == routes.Inspect("base")
assert !routes.allowed(paused, restore)
assert routes.allowed({...paused, phase: routes.Configuring}, restore)
assert routes.allowed(paused, routes.Publish("base", null))
assert !routes.allowed({...paused, phase: routes.Running}, routes.Publish("base", null))

proc corrupt(file: FsFile, data: Bytes, unsupported = false) -> Result[Unit] {
  file.resize(data.len())?
  file.write_at(0, data)?
  if let Err(problem) = image.verify(file) {
    if unsupported { assert problem is errors.VmmError.Unsupported } else { assert problem is errors.VmmError.Invalid }
    return Ok(())
  }
  fail "accepted corrupt image"
}

pure change(data: Bytes, at: Int, value: Bytes) -> Bytes {
  bytes.concat([data[..at], value, data[at + value.len()..]])
}

proc damaged(dir: Path, saved: image.Image) -> Result[Unit] {
  let file = fs.open_file(dir / "test", create: true, exclusive: true)?
  defer file.close()
  let data = saved.file.read_at(0, saved.file.size()?)?
  let start = saved.start
  let end = start + saved.state.machine.memory
  let digest = hash.sha256(data[start..end])
  let state = format.encode(saved.state)?
  let header = image.manifest(data[16..32], state, end - start, digest)?
  assert header == data[..112]
  assert data[..8] == b"XVMMSNAP" and data[48..80].hex() == digest.hex()
  assert data[80..112].hex() == hash.sha256(bytes.concat([data[..80],state])).hex()
  let disk = saved.state.devices[3].state
  assert bytes.unpack_le(disk, 8)? == 512 and disk[8..40].hex() == hash.sha256(data[end..]).hex()
  for at in [0, 8, 12, 16, 48, 80, 112, start, end] {
    let changed = (bytes.unpack_le(data, 1, offset: at)? + 1) % 256
    corrupt(file, change(data, at, bytes.pack_le(changed, 1)?), unsupported: at in [8, 12])?
  }
  for at in [32, 40] { corrupt(file, change(data, at, bytes.pack_le(9223372036854775807, 8)?))? }
  for cut in [111, start - 1, end - 1, data.len() - 1] { corrupt(file, data[..cut])? }
  corrupt(file, bytes.concat([data,b"x"]))?
  let mixed = format.encode({...saved.state, memory_digest: bytes.zero(32)?.hex()})?
  corrupt(file, bytes.concat([image.manifest(data[16..32], mixed, end - start, digest)?, mixed, data[start..]]))?
  let smaller = image.manifest(data[16..32], state, end - start - 1, digest)?
  corrupt(file, change(data, 0, smaller))?
  let records = saved.state.devices
  let record = records[3]
  let huge = change(disk, 0, bytes.pack_le(9223372036854775807, 8)?)
  (dir / "test").chmod(0o600)
  let future = [@records[..3], {...record, kind: "block-v2", state: b""}]
  for altered in [records[..3], [@records, record], [@records[..3], {...record, id: "other"}],
    future, [@records[..3], {...record, state: b""}], [@records[..3], {...record, state: huge}]] {
    let encoded = format.encode({...saved.state, devices: altered})?
    let bytes_out = bytes.concat([image.manifest(data[16..32], encoded, end - start, digest)?, encoded, data[start..]])
    file.resize(bytes_out.len())?
    file.write_at(0, bytes_out)?
    if let Err(problem) = slots.generation(dir, "test") {
      if altered == future { assert problem is errors.VmmError.Unsupported } else { assert problem is errors.VmmError.Invalid }
    } else { fail "accepted invalid drive record" }
  }
}

proc denied(dir: Path, name: Str) -> Result[Unit] {
  if let Err(problem) = slots.generation(dir, name) {
    assert problem is slots.Failure.Denied
    return Ok(())
  }
  fail "accepted unsafe slot"
}

proc replace_disk(monitor: events.Monitor, path: Path) -> Result[events.Monitor] {
  let body = json.encode({drive_id: "disk", path_on_host: path.display()})?
  let request = http.Request(method: "PATCH", path: "/drives/disk", body: bytes.from_text(body))
  let handled = routes.handle(monitor.control, request)?
  if let routes.Perform(effect) = handled.decision { return events.perform(monitor, effect) }
  fail "replacement refused"
}

proc restored_copy(parent: Path, dir: Path, generation: Str, source: board.Board) -> Result[Unit] {
  let before = events.Monitor(control: {...paused, phase: routes.Configuring}, server: null, board: null,
    log: log.Log(id: "test", level: log.Off), console: false)
  let loaded = events.restore(before, dir, "base", generation)?
  guard let restored = loaded.board else { fail "missing restored board" }
  var current = restored
  defer board.destroy(current)
  assert loaded.control.phase == routes.Paused
  let original = source.machine.drives[0].path
  let contents = original.read_bytes()?
  let retained = hash.sha256(dir / "base")?.hex()
  assert guest.read(restored.ram, 0, 3)? == b"new"
  guest.write(restored.ram, 0, b"alt")?
  assert guest.read(source.ram, 0, 3)? == b"new"
  if let devices.Block(device) = restored.slots[0].model {
    assert device.file.read_at(0, 512)? == contents
    device.file.write_at(0, bytes.zero(512)?)?
    assert device.file.read_at(0, 512)? == bytes.zero(512)?
  } else { fail "missing restored disk" }
  let next = slots.publish(dir, "clone", null, restored)?
  assert slots.generation(dir, "clone")? == next
  assert hash.sha256(dir / "base")?.hex() == retained
  assert original.read_bytes()? == contents
  let files = routes.SnapshotFiles(state: parent / "state", memory: parent / "memory", differential: false)
  if let Err(problem) = control.create(restored, files) {
    assert problem is errors.VmmError.Unsupported
  } else { fail "legacy snapshot captured anonymous drive" }
  assert !files.state.exists()? and !files.memory.exists()?
  let path = parent / "replacement"
  path.write(contents)
  let fd = unix.open_fd(path)?
  defer unix.close_fd(fd)
  var local: events.Monitor = loaded
  var prior: Str? = null
  for prefix in [p"/proc/self/fd", p"/dev/fd", p"/proc/thread-self/fd", fp"/proc/{process.current_pid()?}/fd"] {
    let local_path = prefix / f"{fd}"
    local = replace_disk(local, local_path)?
    guard let patched = local.board else { fail "missing patched board" }
    current = patched
    assert current.machine.drives[0].path == local_path
    if let devices.Block(device) = current.slots[0].model {
      assert device.backing == block.Named and device.drive.path == local_path
    } else { fail "missing patched disk" }
    if let Err(problem) = control.create(current, files) {
      assert problem is errors.VmmError.Unsupported
    } else { fail "legacy snapshot captured a descriptor path" }
    assert !files.state.exists()? and !files.memory.exists()?
    prior = slots.publish(dir, "descriptor", prior, current)?
    assert slots.generation(dir, "descriptor")? == prior
  }
  let updated = replace_disk(local, path)?
  guard let replaced = updated.board else { fail "missing replacement board" }
  current = replaced
  let _ = control.create(current, files)?
  assert pair.state(files.state)?.machine.drives[0].path == path
  assert files.memory.exists()?
  Ok(())
}

proc alias_listener(parent: Path, dir: Path, source: board.Board) -> Result[Unit] {
  let fd = unix.open_fd(parent, flags: ["directory"])?
  defer unix.close_fd(fd)
  let settings = machine.Vsock(guest_cid: 10, path: fp"/dev/fd/{fd}/listener")
  let listener = vsock.open(settings)?
  defer vsock.close(listener)
  let model = devices.Vsock(listener)
  let named = {...source, machine: {...source.machine, drives: [], vsock: settings},
    slots: [board.Slot(id: "vsock", model:)], bus: bus.fresh([model], false)?}
  let files = routes.SnapshotFiles(state: parent / "alias-state", memory: parent / "alias-ram", differential: false)
  if let Err(problem) = control.create(named, files) {
    assert problem is errors.VmmError.Unsupported
  } else { fail "legacy snapshot captured a listener alias" }
  assert !files.state.exists()? and !files.memory.exists()?
  let generation = slots.publish(dir, "alias-listener", null, named)?
  assert slots.generation(dir, "alias-listener")? == generation
  Ok(())
}

proc listener_capture(parent: Path, dir: Path, source: board.Board) -> Result[Unit] {
  let path = fp"{env.get("HOME")?}/.s/vsock-{random.secure_bytes(8)?.hex()}"
  path.parent().mkdir(parents: true)
  let settings = machine.Vsock(guest_cid: 10, path:)
  let listener = vsock.open(settings)?
  defer vsock.close(listener)
  let model = devices.Vsock(listener)
  let named = {...source, machine: {...source.machine, drives: [], vsock: settings},
    slots: [board.Slot(id: "vsock", model:)], bus: bus.fresh([model], false)?}
  let generation = slots.publish(dir, "socket", null, named)?
  let restored = slots.load(dir, "socket", generation)?
  defer board.destroy(restored)
  assert restored.machine.drives.is_empty()
  guard let socket = restored.machine.vsock else { fail "missing restored listener" }
  assert socket.path != path and socket.path.exists()?
  let files = routes.SnapshotFiles(state: parent / "socket-state", memory: parent / "socket-ram", differential: false)
  if let Err(problem) = control.create(restored, files) {
    assert problem is errors.VmmError.Unsupported
  } else { fail "legacy snapshot captured a process-local listener" }
  assert !files.state.exists()? and !files.memory.exists()?
  let next = slots.publish(dir, "socket-copy", null, restored)?
  assert slots.generation(dir, "socket-copy")? == next
  let _ = control.create(named, files)?
  assert pair.state(files.state)?.machine.vsock == settings
  Ok(())
}

proc malformed(dir: Path, saved: image.Image, state: format.State) -> Result[Unit] {
  let data = saved.file.read_at(0, saved.file.size()?)?
  let encoded = format.encode(state)?
  let size = state.machine.memory
  let digest = hash.sha256(data[saved.start..saved.start + size])
  let header = image.manifest(data[16..32], encoded, size, digest)?
  let path = dir / "malformed"
  path.write(bytes.concat([header, encoded, data[saved.start..]]))
  path.chmod(0o600)
  assert slots.generation(dir, "malformed")? == saved.generation
  match slots.load(dir, "malformed", saved.generation) {
    Err(problem) => { assert problem is errors.VmmError.Invalid }
    Ok(restored) => { board.destroy(restored)?; fail "accepted invalid saved integer" }
  }
  path.unlink()?
  Ok(())
}

proc saved_integers(dir: Path, saved: image.Image, model: devices.Model) -> Result[Unit] {
  let state = saved.state
  let cpu = state.processors[0]
  for offset in [224, 248] {
    for high in [b"\x00\x00\x00\x80", b"\x01\x00\x00\x00"] {
      let special = change(cpu.special_registers, offset + 4, high)
      malformed(dir, saved, {...state, processors: [{...cpu, special_registers: special}]})?
    }
  }
  for pci in [false, true] {
    let original = bus.fresh([model], pci)?
    for accepted in [-1, 8589934592] {
      let altered = match original {
        bus.Windows(items) => bus.Windows([{...items[0], status: 3, accepted}])
        bus.Pci(items) => bus.Pci({...items, functions: [{...items.functions[0], status: 3, accepted}]})
      }
      let records = [@state.devices[..2], transports.save(altered, [])?, @state.devices[3..]]
      malformed(dir, saved, {...state, machine: {...state.machine, pci}, devices: records})?
    }
  }
  Ok(())
}

proc publication(parent: Path) -> Result[Unit] {
  let folder = parent / "slots"
  folder.mkdir()
  folder.chmod(0o755)
  let denied_grant = slots.acquire(folder)
  folder.chmod(0o700)
  assert slots.directory(denied_grant) is Err(_)
  let grant = slots.acquire(folder)
  let dir = slots.directory(grant)?
  let fd = match grant { slots.Directory(value) => value, else => { fail "missing grant" } }
  defer unix.close_fd(fd)
  folder.rename(to: parent / "moved")
  folder.mkdir()
  assert slots.directory(slots.Missing) is Err(_)
  assert !slots.owned(applet.current_euid() + 1, 0o600, 1)
  var vm = kvm.create()?
  defer kvm.destroy(vm)
  vm = kvm.add_vcpu(vm)?
  kvm.set_cpuid(vm.vcpus[0], kvm.supported_cpuid(vm)?)?
  let ram = guest.allocate(parent, machine.MEBIBYTE)?
  defer guest.release(ram)
  let drive = machine.Drive(id: "disk", path: parent / "disk", root: true)
  drive.path.write(random.secure_bytes(512)?)
  let device = block.open(drive)?
  defer block.close(device)
  let model = devices.Block(device)
  let description = machine.Machine(memory: ram.size, boot: machine.BootSource(kernel: p"kernel"), drives: [drive])
  let source = board.Board(machine: description, vm:, ram:, uart: uart.Uart(), keyboard: keyboard.Keyboard(),
    slots: [board.Slot(id: drive.id, model:)], bus: bus.fresh([model], false)?)
  let path = dir / "base"
  (dir / ".tmp-orphan").write("unpublished")
  denied(dir, ".tmp-orphan")?
  assert slots.publish(dir, "base", bytes.zero(16)?.hex(), source) is Err(_)
  assert !path.exists()?
  let first = slots.publish(dir, "base", null, source)?
  assert ! (folder / "base").exists()?
  assert slots.generation(dir, "base")? == first
  assert slots.publish(dir, "base", null, source) is Err(_)
  let old = fs.open_file(path, writable: false)?
  defer old.close()
  let original = image.verify(old)?
  saved_integers(dir, original, model)?
  damaged(parent, original)?
  for readonly in [false, true] {
    let copy = image.disk(original, dir, {...drive, read_only: readonly}, original.start + ram.size, 512)?
    assert !copy.drive.path.exists()?
    let contents = device.file.read_at(0,512)?
    assert copy.file.read_at(0,512)? == contents
    assert (copy.file.write_at(0, bytes.zero(512)?) is Err(_)) == readonly
    assert device.file.read_at(0,512)? == contents
    block.close(copy)?
  }
  guest.write(ram, 0, b"new")?
  let raced = fs.open_file(path, writable: false)?
  let second = match slots.publish(dir, "base", first, source) {
    Ok(value) => value
    Err(problem) => { raced.close()?; return Err(problem) }
  }
  let refreshed = slots.refresh_reader(path, raced)?
  defer refreshed.close()
  assert image.verify(refreshed)?.generation == second
  assert raced.identity() is Err(_)
  restored_copy(parent, dir, second, source)?
  listener_capture(parent, dir, source)?
  alias_listener(parent, dir, source)?
  assert first != second and image.verify(old)?.generation == first
  assert slots.publish(dir, "base", first, source) is Err(_)
  if let Err(problem) = slots.load(dir, "base", first) { assert problem is slots.Failure.Conflict } else { fail "loaded stale generation" }
  let lock = fs.lock(dir / ".", nonblocking: true)?
  assert slots.publish(dir, "base", second, source) is Err(_)
  fs.unlock(lock)?
  let bad = {...source, machine: {...description, boot: null}}
  assert slots.publish(dir, "base", second, bad) is Err(_)
  assert slots.generation(dir, "base")? == second
  assert (dir / ".tmp-orphan").read_text()? == "unpublished"
  assert (parent / "moved").glob(".tmp-*")?.len() == 1
  fs.link(path, dir / "alias")?
  denied(dir, "base")?
  (dir / "alias").unlink()
  path.chmod(0o644)
  denied(dir, "base")?
  let unsafe = fs.open_file(path, writable: false)?
  if let Err(problem) = slots.refresh_reader(path, unsafe) {
    assert problem is slots.Failure.Denied
  } else { fail "accepted unsafe refreshed slot" }
  assert unsafe.identity() is Err(_)
  path.chmod(0o600)
  (dir / "sub").mkdir()
  denied(dir, "sub")?
  fs.mkfifo(dir / "pipe", 0o600)
  denied(dir, "pipe")?
  (dir / "link").symlink(to: path)
  denied(dir, "link")?
  Ok(())
}
tempdir parent { publication(parent)? }
print "native snapshot controls passed"
