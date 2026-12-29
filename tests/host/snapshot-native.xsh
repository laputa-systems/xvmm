use api.http
use api.routes
use contracts.errors
use contracts.machine
use devices.block.block
use devices.irq.keyboard
use devices.serial.uart
use host.kvm
use lifecycle.board
use lifecycle.bus
use lifecycle.devices
use memory.guest
use snapshot.state.format
use snapshot.store.image
use snapshot.store.slots

const CREATE = "/xvmm/v1/snapshots/create"
const LOAD = "/xvmm/v1/snapshots/load"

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

proc corrupt(file: FsFile, data: Bytes) -> Result[Unit] {
  file.resize(data.len())?
  file.write_at(0, data)?
  if let Err(problem) = image.verify(file) {
    assert problem is errors.VmmError.Invalid or problem is errors.VmmError.Unsupported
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
    corrupt(file, change(data, at, bytes.pack_le(changed, 1)?))?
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
  for altered in [records[..3], [@records, record], [@records[..3], {...record, id: "other"}],
    [@records[..3], {...record, kind: "block-v2"}], [@records[..3], {...record, state: huge}]] {
    let encoded = format.encode({...saved.state, devices: altered})?
    let bytes_out = bytes.concat([image.manifest(data[16..32], encoded, end - start, digest)?, encoded, data[start..]])
    file.resize(bytes_out.len())?
    file.write_at(0, bytes_out)?
    if let Err(problem) = slots.generation(dir, "test") {
      assert problem is errors.VmmError.Invalid or problem is errors.VmmError.Unsupported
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
  let vm = kvm.add_vcpu(kvm.create()?)?
  defer kvm.destroy(vm)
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
  let second = slots.publish(dir, "base", first, source)?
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
