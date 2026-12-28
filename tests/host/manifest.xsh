use contracts.errors
use contracts.machine
use memory.guest
use snapshot.state.format
use snapshot.store.block as saved_block
use snapshot.store.manifest
use virtio.queue.ring

const GEN = b"0123456789abcdef"
const MIB = machine.MEBIBYTE
const LIMITS = manifest.Limits(state: 65536, memory: MIB, total: 2097152)

pure replace(data: Bytes, at: Int, part: Bytes) -> Bytes {
  bytes.concat([data[..at], part, data[at + part.len()..]])
}

let vector = manifest.encode(GEN, b"abc", MIB, bytes.concat([GEN, GEN]))?
assert vector.len() == 112
assert vector[80..].hex() == "87e32d078a49a83f074914b2ff6c1165efba9563f4d4484f9fb2825f6f08fcec"
assert manifest.encode(b"", b"abc", MIB, bytes.zero(32)?) is Err(_)
assert manifest.encode(GEN, b"abc", MIB, bytes.zero(31)?) is Err(_)
let extent = MIB + 115
assert manifest.inspect(vector, extent, LIMITS)?.state == 3
for n in range(112) {
  assert manifest.inspect(vector[..n], extent, LIMITS) is Err(errors.VmmError.Invalid {..})
}
for at in [8, 12] {
  assert manifest.inspect(replace(vector, at, b"\x02"), extent, LIMITS) is Err(errors.VmmError.Unsupported {..})
}
for at in [32, 40] {
  for value in [0, 9223372036854775807, -1] {
    let corrupt = replace(vector, at, bytes.pack_signed(value, 8, "little")?)
    assert manifest.inspect(corrupt, extent, LIMITS) is Err(errors.VmmError.Invalid {..})
  }
}
assert manifest.inspect(vector, extent - 1, LIMITS) is Err(_)
assert manifest.inspect(vector, extent, {...LIMITS, total: extent - 1}) is Err(_)
assert manifest.inspect(vector, extent, {...LIMITS, memory: MIB - 1}) is Err(_)
assert manifest.inspect(vector, extent, {...LIMITS, state: 2}) is Err(_)

pure block(drive: machine.Drive, data: Bytes, pending: Int?) -> Result[format.Device] {
  let queue = ring.Queue(size: 8, ready: true, descriptors: 0, driver: 4096, device: 8192)
  let bounds = saved_block.Bounds(ram: guest.ranges(MIB), drive:, slots: 2)
  let suffix = saved_block.encode(saved_block.State(queue:, accepted: 0, pending:), bounds)?
  let fields = bytes.concat([bytes.pack_le(data.len(), 8)?, hash.sha256(data).base64().base64_decode()?, suffix])
  Ok(format.Device(id: drive.id, kind: "block-v1", state: fields))
}

pure container(saved: format.State, ram: Bytes, disks: Bytes, generation = GEN) -> Result[Bytes] {
  let state = format.encode(saved)?
  let header = manifest.encode(generation, state, ram.len(), hash.sha256(ram).base64().base64_decode()?)?
  Ok(bytes.concat([header, state, ram, disks]))
}

let cpu = format.Processor(
  id: 0, registers: bytes.zero(144)?, special_registers: bytes.zero(312)?, extended_state: bytes.zero(4096)?,
  extended_control: bytes.zero(392)?, debug_registers: bytes.zero(128)?, local_apic: bytes.zero(1024)?,
  events: bytes.zero(64)?, run_state: bytes.zero(4)?, features: bytes.zero(8)?, msrs: bytes.zero(8)?, tsc_khz: 1,
)
let root = machine.Drive(id: "a", root: true, path: p"/never/open")
let other = machine.Drive(id: "b", root: false, path: p"/also/absent")
let a = block(root, b"one", 1)?
let b = block(other, b"two", 0)?
let config = machine.Machine(memory: MIB, drives: [root, other])
let ram = bytes.zero(MIB)?
let saved = format.State(
  machine: config, processors: [cpu], devices: [a, b], memory_digest: hash.sha256(ram).hex(),
  platform: format.Platform(interrupt_chips: [bytes.zero(520)? for _ in range(3)], timer: bytes.zero(112)?, clock: bytes.zero(48)?),
)
let image = container(saved, ram, b"onetwo")?
assert manifest.verify(image, LIMITS)? == saved
let empty = {...saved, machine: {...config, drives: []}, devices: []}
assert manifest.verify(container(empty, ram, b"")?, LIMITS)? == empty
for at in [0, 16, 48, 80, 112, image.len() - 7, image.len() - 1] {
  let byte = if image[at..at + 1] == b"x" { b"y" } else { b"x" }
  assert manifest.verify(replace(image, at, byte), LIMITS) is Err(errors.VmmError.Invalid {..})
}
assert manifest.verify(image[..image.len() - 1], LIMITS) is Err(_)
assert manifest.verify(bytes.concat([image, b"x"]), LIMITS) is Err(_)
let broken: List[format.State] = [
  {...saved, memory_digest: null}, {...saved, memory_digest: hash.sha256(b"x").hex()},
  {...saved, machine: {...config, memory: 2 * MIB}}, {...saved, processors: []},
  {...saved, devices: [b, a]}, {...saved, devices: [a]}, {...saved, devices: [a, b, a]},
  {...saved, devices: [a, {...b, id: root.id}], machine: {...config, drives: [root, root]}},
  {...saved, devices: [a, {...b, state: b.state[..40]}]},
  {...saved, devices: [a, block(other, b"two", null)?]},
  {...saved, devices: [a, block(other, b"two", 1)?]},
  {...saved, devices: [a, {...b, state: replace(b.state, 40, b"\x02")}]},
  {...saved, devices: [a, {...b, state: replace(b.state, 60, b"\x01")}]},
  {...saved, devices: [a, {...b, kind: "unknown"}]},
  {...saved, devices: [a, {...b, state: replace(b.state, 0, bytes.pack_le(9223372036854775807, 8)?)}]},
]
for bad in broken {
  assert manifest.verify(container(bad, ram, b"onetwo")?, LIMITS) is Err(_)
}
let next_ram = replace(ram, 0, b"nonce")
let next_cpu = {...cpu, registers: replace(cpu.registers, 0, b"nonce")}
let next = {...saved, memory_digest: hash.sha256(next_ram).hex(), processors: [next_cpu], devices: [block(root, b"new", null)?, b]}
let replacement = container(next, next_ram, b"newtwo", generation: b"fedcba9876543210")?
assert manifest.verify(replacement, LIMITS)? == next
let dir = fs.tempdir()?
dir.write_atomic(p"slot", image, mode: 0o600, replace: "regular_or_absent")
let held = dir.read_chunks(p"slot")?
dir.write_atomic(p".tmp-candidate", replacement, mode: 0o600, replace: "regular_or_absent")
assert dir.rename(from: p".tmp-candidate", to: p"slot", replace: false) is Err(_)
assert dir.read_regular(p"slot", max_bytes: LIMITS.total)?.data == image
dir.rename(from: p".tmp-candidate", to: p"slot", replace: true)
dir.fsync(p".")
assert bytes.concat(held.collect()) == image
let fresh = dir.read_regular(p"slot", max_bytes: LIMITS.total)?
assert fresh.mode.bit_and(0o7777) == 0o600 and fresh.nlink == 1
assert fresh.data == replacement
dir.symlink(target: p"slot", path: p"alias")
assert dir.read_regular(p"alias", max_bytes: LIMITS.total) is Err(_)
assert dir.write_atomic(p"alias", image, mode: 0o600, replace: "regular_or_absent") is Err(_)
assert dir.read_regular(p"slot", max_bytes: LIMITS.total)?.data == replacement
print "snapshot manifest and rooted replacement controls passed"
