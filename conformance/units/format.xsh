##! The encoding of a machine's state: format.xsh -- CASE.

use contracts.machine
use driver
use snapshot.state.format
use told

const VERSION_AT = 8
const PADDING_AT = 12
const DIGEST_AT = 16
const PAYLOAD_AT = 80
const ENTRY = 40

pure word(value: Int) -> Result[Bytes] { bytes.pack_le(value, 4) }

type Leaf = {function: Int, index: Int = 0, eax: Int = 0, ebx: Int = 0, ecx: Int = 0, edx: Int = 0}

# struct kvm_cpuid2.
pure features(leaves: List[Leaf]) -> Result[Bytes] {
  let entries = [bytes.concat([
    word(leaf.function)?, word(leaf.index)?, word(0)?, word(leaf.eax)?, word(leaf.ebx)?, word(leaf.ecx)?, word(leaf.edx)?, bytes.zero(12)?,
  ]) for leaf in leaves]
  Ok(bytes.concat([word(leaves.len())?, word(0)?, @entries]))
}

const LEAVES = [
  Leaf(function: 0, eax: 16, ebx: 1752462657, ecx: 1145913699, edx: 1769238117), Leaf(function: 1, eax: 8392466, ebx: 2048, ecx: 4277678595, edx: 395049983),
  Leaf(function: 7, ebx: 563909545, ecx: 4196106, edx: 16), Leaf(function: 7, index: 1, eax: 48), Leaf(function: 2147483649, ecx: 1983, edx: 802421759),
]

pure processor(id: Int) -> Result[format.Processor] {
  Ok(format.Processor(
    id:, registers: driver.pattern(id + 1, 144)?, special_registers: driver.pattern(id + 2, 312)?, extended_state: driver.pattern(id + 3, 4096)?,
    extended_control: driver.pattern(id + 4, 392)?, debug_registers: driver.pattern(id + 5, 128)?, local_apic: driver.pattern(id + 6, 1024)?,
    events: driver.pattern(id + 7, 64)?, run_state: word(id)?, features: features(LEAVES)?,
    msrs: bytes.concat([word(2)?, word(0)?, driver.pattern(id + 8, 32)?]), tsc_khz: 4294967295 - id,
  ))
}

pure sample() -> Result[format.State] {
  let described = machine.Machine(
    vcpus: 2, memory: 8589934592, track_dirty_pages: true, pci: true,
    boot: machine.BootSource(kernel: p"/work/kernel", initrd: p"initrd with space", arguments: "quote=\" back=\\ é"),
    drives: [
      machine.Drive(id: "a", path: p"/work/a", root: true, read_only: true, partuuid: "0eaa91a0-01", writeback: true),
      machine.Drive(id: "b", path: p"b", root: false),
    ],
    interfaces: [machine.NetworkInterface(id: "net", tap: "tap0", mac: b"\x06\x00\x00\x00\x00\x01"), machine.NetworkInterface(id: "other", tap: "tap1", mac: null)],
    vsock: machine.Vsock(guest_cid: 4294967294, path: p"vsock.sock"),
  )
  Ok(format.State(
    machine: described, processors: [processor(0)?, processor(1)?],
    platform: format.Platform(interrupt_chips: [driver.pattern(20 + chip, 520)? for chip in range(3)], timer: driver.pattern(30, 112)?, clock: driver.pattern(31, 48)?),
    devices: [
      format.Device(id: "a", kind: "block", state: driver.pattern(40, 300)?), format.Device(id: "b", kind: "block", state: b""),
      format.Device(id: "é\n\"", kind: "net", state: b"\x00\xff\x0a"),
    ],
    memory_digest: "ab".repeat(32)?,
  ))
}

pure small() -> Result[format.State] {
  Ok(format.State(machine: machine.Machine(), processors: [], platform: format.Platform(interrupt_chips: [], timer: b"", clock: b""), devices: [], memory_digest: null))
}

pure tried(data: Bytes) -> Str { match format.decode(data) { Ok(_) => "accepted", Err(problem) => told.fault(problem) } }

pure patched(data: Bytes, at: Int, part: Bytes) -> Bytes { bytes.concat([data[..at], part, data[at + part.len()..]]) }

# The file again with another payload and its right digest.
pure sealed(head: Bytes, payload: Bytes) -> Bytes { bytes.concat([head[..DIGEST_AT], bytes.from_text(hash.sha256(payload).hex()), payload]) }

let state = sample()?
let whole = format.encode(state)?
let back = format.decode(whole)?
print f"control {tried(whole)}"

match args[0] {
  "codec" => {
    print f"same {back == state}"
    print f"small {format.decode(format.encode(small()?)?)? == small()?}"
    print f"machine {back.machine == state.machine}"
    print f"digest of the memory {back.memory_digest == state.memory_digest}"
    print f"repeatable {format.encode(back)? == whole}"
    print f"magic {whole[..VERSION_AT] == format.MAGIC} version {bytes.unpack_le(whole, 4, offset: VERSION_AT)?} padding {whole[PADDING_AT..DIGEST_AT].hex()}"
    print f"digest {whole[DIGEST_AT..PAYLOAD_AT] == bytes.from_text(hash.sha256(whole[PAYLOAD_AT..]).hex())}"
  }
  "cpu" => {
    print f"count {back.processors.len()}"
    for index in range(back.processors.len()) {
      let got = back.processors[index]
      let put = state.processors[index]
      print f"{got.id}: registers {got.registers == put.registers} {got.special_registers == put.special_registers} state {got.extended_state == put.extended_state} {got.extended_control == put.extended_control} {got.debug_registers == put.debug_registers}"
      print f"{got.id}: events {got.events == put.events} {got.run_state == put.run_state} features {got.features == put.features} msrs {got.msrs == put.msrs} clock rate {got.tsc_khz}"
    }
  }
  "interrupt" => {
    print f"chips {back.platform.interrupt_chips == state.platform.interrupt_chips} {back.platform.interrupt_chips.len()}"
    print f"local {([f"{back.processors[index].local_apic == state.processors[index].local_apic}" for index in range(2)]).join(" ")}"
    let swapped = {...state, platform: {...state.platform, interrupt_chips: [state.platform.interrupt_chips[index] for index in [2, 0, 1]]}}
    print f"order {format.decode(format.encode(swapped)?)? == swapped}"
  }
  "timer" => {
    print f"timer {back.platform.timer == state.platform.timer} clock {back.platform.clock == state.platform.clock}"
    let zero = {...state, platform: {...state.platform, timer: bytes.zero(112)?, clock: bytes.zero(48)?}}
    print f"zero {format.decode(format.encode(zero)?)? == zero}"
  }
  "devices" => {
    for index in range(back.devices.len()) { print f"{back.devices[index].kind} {back.devices[index] == state.devices[index]} {back.devices[index].state.len()}" }
    let many = {...state, devices: [format.Device(id: f"d{index}", kind: "block", state: driver.pattern(index, index)?) for index in range(100)]}
    print f"many {format.decode(format.encode(many)?)? == many}"
  }
  "incompatible-cpu" => {
    let saved = features(LEAVES)?
    print f"same {told.done(format.require_features(saved, saved))}"
    for {name, leaf} in [
      {name: "vendor", leaf: {...LEAVES[0], ebx: 1970169159}}, {name: "highest leaf", leaf: {...LEAVES[0], eax: 13}},
      {name: "leaf 1 ecx", leaf: {...LEAVES[1], ecx: 4277678594}}, {name: "leaf 1 edx", leaf: {...LEAVES[1], edx: 395049982}},
      {name: "leaf 1 identity", leaf: {...LEAVES[1], eax: 0, ebx: 0}}, {name: "OSXSAVE", leaf: {...LEAVES[1], ecx: 4277678595 - 134217728}},
      {name: "more in leaf 1", leaf: {...LEAVES[1], ecx: 4294967295, edx: 4294967295}},
      {name: "leaf 7 ebx", leaf: {...LEAVES[2], ebx: 563909544}}, {name: "leaf 7 ecx", leaf: {...LEAVES[2], ecx: 4196104}}, {name: "leaf 7 edx", leaf: {...LEAVES[2], edx: 0}},
      {name: "leaf 0x80000001 ecx", leaf: {...LEAVES[4], ecx: 1982}}, {name: "leaf 0x80000001 edx", leaf: {...LEAVES[4], edx: 802421758}},
    ] {
      let offered = features([if entry.function == leaf.function and entry.index == leaf.index { leaf } else { entry } for entry in LEAVES])?
      print f"{name} {told.done(format.require_features(saved, offered))}"
    }
    print f"no leaf 7 {told.done(format.require_features(saved, features([LEAVES[index] for index in [0, 1, 4]])?))}"
    print f"no features {told.done(format.require_features(saved, features([])?))}"
  }
  "incompatible-abi" => {
    print f"same {told.done(format.require_layout(state))}"
    let first = state.processors[0]
    let changes = [
      {name: "registers", processor: {...first, registers: first.registers[..-8]}}, {name: "special registers", processor: {...first, special_registers: first.special_registers[..-8]}},
      {name: "extended state", processor: {...first, extended_state: first.extended_state[..-1]}}, {name: "extended control", processor: {...first, extended_control: b""}},
      {name: "debug registers", processor: {...first, debug_registers: bytes.zero(129)?}}, {name: "local APIC", processor: {...first, local_apic: bytes.zero(4096)?}},
      {name: "events", processor: {...first, events: bytes.zero(40)?}}, {name: "run state", processor: {...first, run_state: bytes.zero(8)?}},
      {name: "feature count", processor: {...first, features: bytes.concat([word(6)?, first.features[4..]])}}, {name: "no feature count", processor: {...first, features: b""}},
      {name: "msr count", processor: {...first, msrs: bytes.concat([word(268435457)?, first.msrs[4..]])}}, {name: "number", processor: {...first, id: 1}},
    ]
    for {name, processor} in changes { print f"{name} {told.done(format.require_layout({...state, processors: [processor, state.processors[1]]}))}" }
    print f"processor missing {told.done(format.require_layout({...state, processors: [first]}))}"
    print f"processors swapped {told.done(format.require_layout({...state, processors: [state.processors[1], first]}))}"
    for {name, platform} in [
      {name: "two chips", platform: {...state.platform, interrupt_chips: state.platform.interrupt_chips[..2]}},
      {name: "short chip", platform: {...state.platform, interrupt_chips: [chip[..-8] for chip in state.platform.interrupt_chips]}},
      {name: "timer", platform: {...state.platform, timer: bytes.zero(72)?}}, {name: "clock", platform: {...state.platform, clock: bytes.zero(8)?}},
    ] { print f"{name} {told.done(format.require_layout({...state, platform}))}" }
  }
  "version" => { for version in [0, format.VERSION, format.VERSION + 1, 65537, 4294967295] { print f"{version} {tried(patched(whole, VERSION_AT, word(version)?))}" } }
  "unknown" => {
    print f"magic {tried(patched(whole, 0, b"XVMMDATA"))}"
    print f"padding {tried(patched(whole, PADDING_AT, b"\x01"))}"
    print f"altered payload {tried(patched(whole, PAYLOAD_AT + 200, b"\xff\x00\xff"))}"
    print f"altered digest {tried(patched(whole, DIGEST_AT, if whole[DIGEST_AT..DIGEST_AT + 1] == b"0" { b"1" } else { b"0" }))}"
    print f"digest in capitals {tried(patched(whole, DIGEST_AT, bytes.from_text(whole[DIGEST_AT..PAYLOAD_AT].decode_lossy().upper())))}"
    print f"more after the payload {tried(bytes.concat([whole, b"\x00"]))}"
    print f"sealed with more {tried(sealed(whole, bytes.concat([whole[PAYLOAD_AT..], b"\x00"])))}"
    print f"sealed with less {tried(sealed(whole, whole[PAYLOAD_AT..-1]))}"
    print f"sealed noise {tried(sealed(whole, driver.pattern(9, 5000)?))}"
    print f"sealed nothing {tried(sealed(whole, b""))}"
    print f"sealed twice {tried(sealed(whole, bytes.concat([whole[PAYLOAD_AT..], whole[PAYLOAD_AT..]])))}"
  }
  "truncated" => {
    let lengths = [@[length for length in range(100)], @[whole.len() * part / 64 for part in range(1, 64)], whole.len() - 1]
    let outcomes = [tried(whole[..length]) for length in lengths] |> unique-by { |outcome| outcome } |> collect
    print f"cut {outcomes.join(" ")}"
    let payload = whole[PAYLOAD_AT..]
    let resealed = [tried(sealed(whole, payload[..payload.len() * part / 64])) for part in range(64)] |> unique-by { |outcome| outcome } |> collect
    print f"cut and sealed {resealed.join(" ")}"
  }
  else => { exit 2 }
}
