use api.routes
use contracts.errors
use contracts.machine
use lifecycle.board
use memory.guest

proc descriptors() -> Result[Int] { Ok((fs.children(p"/proc/self/fd")? |> collect).len()) }

proc vm_size() -> Result[Int] {
  let status = fp"/proc/self/status".read_text()?
  for line in status.lines() {
    if line.starts_with("VmSize:") { return Ok(line.split(":")[1].replace("kB", with: "").trim().parse_int()?) }
  }
  fail "no VmSize in status"
}

# The machine fails after this process created a VM and opened the drive, on
# the boot kernel that does not exist. The error is the host missing-file error
# (errno 2) and nothing the build opened or mapped may remain.
assert p"/dev/kvm".kind()? == "char"
tempdir dir {
  let disk = dir / "disk"
  let kernel = dir / "absent"
  disk.write(bytes.zero(512)?)
  assert !kernel.exists()?
  let before = descriptors()?
  let mapped = vm_size()?
  let description = machine.Machine(
    memory: 67108864, boot: machine.BootSource(kernel:), drives: [machine.Drive(id: "d", path: disk, root: false)],
  )
  let problem = match board.build(description) {
    Ok(_) => { exit 1 }
    Err(problem) => problem
  }
  assert problem is NotFound
  assert problem.errno == 2
  assert descriptors()? == before
  assert vm_size()? - mapped < 2048
  assert disk.read_bytes()? == bytes.zero(512)?
  # Opening stops at the first device that fails; the drive opened before it
  # is still released, and no VM is created before devices open.
  let partial = machine.Machine(
    memory: 67108864, boot: machine.BootSource(kernel:), drives: [machine.Drive(id: "a", path: disk, root: false), machine.Drive(id: "b", path: kernel, root: false)],
  )
  let missing = match board.build(partial) {
    Ok(_) => { exit 1 }
    Err(problem) => problem
  }
  assert missing is NotFound
  assert missing.errno == 2
  assert descriptors()? == before
  assert vm_size()? - mapped < 2048
  assert disk.read_bytes()? == bytes.zero(512)?
}
let control = routes.Control(id: "unit", phase: routes.Configuring, machine: machine.Machine())
assert !routes.completed(control, routes.Start, "not started")?.ends
assert routes.completed(control, routes.Load(routes.LoadFiles(state: p"state", memory: p"memory", resume: false, track_dirty_pages: false)), "not loaded")?.ends
# A failed release keeps the first failure as source and every failed release,
# and the combined text names them all.
let first = errors.VmmError.Host("first")
let second = errors.VmmError.Host("second")
let third = errors.VmmError.Host("third")
let text = errors.combined(first, [second, third])
assert "first" in text and "second" in text and "third" in text
let unreleased: Error = errors.BuildFailure.Unreleased(text, source: first, cleanup: [second, third])
let kept = match unreleased {
  errors.BuildFailure.Unreleased {source, cleanup, ..} => f"{source.message} {cleanup.len()} {cleanup[1].message}"
  else => ""
}
assert kept == "first 2 third"
print "build cleanup controls passed"
