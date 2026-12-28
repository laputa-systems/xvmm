use api.routes
use contracts.errors
use contracts.machine
use devices.irq.keyboard
use devices.serial.uart
use host.kvm
use lifecycle.board
use lifecycle.bus
use memory.guest
use snapshot.store.pair

# The legacy two-file create refuses to replace an existing pair, and refuses
# unsafe destinations, before mutating either name (docs/lanes.md). This is the
# positive control for that refusal; the full monitor is exercised by the
# conformance cases. The snapshot unit lands after this control is committed.
proc sample(dir: Path, ram: guest.Memory) -> board.Board {
  board.Board(
    machine: machine.Machine(track_dirty_pages: false), vm: kvm.Vm(kvm: -1, fd: -1, vcpus: []), ram: ram,
    uart: uart.Uart(), keyboard: keyboard.Keyboard(), slots: [], bus: bus.Windows([]),
  )
}

proc outcome(board: board.Board, files: routes.SnapshotFiles, data: Bytes) -> Result[Str, Error] {
  match pair.write(board, files, data) {
    Ok(_) => Ok("accepted")
    Err(problem) => Ok(if problem is errors.VmmError.Unsupported { "unsupported" } else if problem is errors.VmmError.Invalid { "invalid" } else { "other" })
  }
}

tempdir dir {
  let ram = guest.allocate(dir, 16384)?
  defer guest.release(ram)?
  let board = sample(dir, ram)
  let state = bytes.from_text("XVMMSTAT-v1 sample state image")
  let target = routes.SnapshotFiles(state: dir / "state", memory: dir / "memory", differential: false)
  (dir / "state").write("old")
  pair.write(board, target, state)?
  assert (dir / "state").read_bytes()? == state
  assert (dir / "memory").metadata()?.size == 16384
  # A second create to the same names is refused and leaves both files intact,
  # even with different state bytes and a changed guest byte.
  let other_state = bytes.from_text("XVMMSTAT-v1 another state image")
  guest.write(ram, 4096, bytes.from_ints([1])?)?
  assert outcome(board, target, other_state)? == "unsupported"
  assert (dir / "state").read_bytes()? == state
  assert (dir / "memory").read_bytes()? == bytes.zero(16384)?
  # A memory name that already exists is refused before touching the state name.
  let clash = routes.SnapshotFiles(state: dir / "fresh", memory: dir / "memory", differential: false)
  assert outcome(board, clash, state)? == "unsupported"
  assert !(dir / "fresh").exists()?
  # Identical names are refused.
  let same = routes.SnapshotFiles(state: dir / "one", memory: dir / "one", differential: false)
  assert outcome(board, same, state)? == "invalid"
  assert !(dir / "one").exists()?
  # A state name holding something other than a short owner placeholder is refused.
  (dir / "long").write("not a placeholder at all")
  let long = routes.SnapshotFiles(state: dir / "long", memory: dir / "other", differential: false)
  assert outcome(board, long, state)? == "unsupported"
  assert (dir / "long").read_text()? == "not a placeholder at all"
  assert !(dir / "other").exists()?
  # A short placeholder is replaced, as the SNAP/create case relies on.
  let short_state = bytes.from_text("XVMMSTAT v1 longer image")
  (dir / "long2").write("old")
  pair.write(board, routes.SnapshotFiles(state: dir / "long2", memory: dir / "other2", differential: false), short_state)?
  assert (dir / "long2").read_bytes()? == short_state
  assert (dir / "other2").metadata()?.size == 16384
}
print "snapshot replacement refusal controls passed"
