##! Writes states that no monitor may continue: state.xsh -- CHANGE. It reads
##! the file state, writes each variant to a file state.INDEX and prints its name.

use snapshot.state.format

type Variant = {name: Str, data: Bytes}

const VERSION_AT = 8
const DIGEST_AT = 16
const PAYLOAD_AT = 80
const ENTRY = 40
const EBX = 1
const EDX = 3

pure patched(data: Bytes, index: Int, part: Bytes) -> Bytes { bytes.concat([data[..index], part, data[index + part.len()..]]) }

pure word(data: Bytes, index: Int) -> Result[Int] {
  guard let value = bytes.read_le(data, 4, index) else { fail f"no word at {index}" }
  Ok(value)
}

pure sealed(head: Bytes, payload: Bytes) -> Result[Bytes] { Ok(bytes.concat([head[..DIGEST_AT], bytes.from_text(hash.sha256(payload).hex()), payload])) }

# The CPUID leaves of a processor with more bits set in one register.
pure featured(features: Bytes, function: Int, register: Int, bits: Int) -> Result[Bytes] {
  for index in range(word(features, 0)?) {
    let start = 8 + index * ENTRY
    if word(features, start)? == function and word(features, start + 4)? == 0 {
      let place = start + 12 + register * 4
      return Ok(patched(features, place, bytes.pack_le(word(features, place)?.bit_or(bits), 4)?))
    }
  }
  fail f"no leaf {function}"
}

proc variants(change: Str, whole: Bytes) -> Result[List[Variant]] {
  let state = format.decode(whole)?
  let first = state.processors[0]
  match change {
    "incompatible-cpu" => Ok([
      # No processor that runs these cases has AMX tiles.
      Variant(name: "unknown feature", data: format.encode({...state, processors: [{...first, features: featured(first.features, 7, EDX, 16777216)?}, @state.processors[1..]]})?),
      Variant(name: "other vendor", data: format.encode({...state, processors: [{...first, features: featured(first.features, 0, EBX, 4294967295)?}, @state.processors[1..]]})?),
    ])
    "incompatible-abi" => Ok([
      Variant(name: "short registers", data: format.encode({...state, processors: [{...first, registers: first.registers[..-8]}, @state.processors[1..]]})?),
      Variant(name: "long registers", data: format.encode({...state, processors: [{...first, registers: bytes.concat([first.registers, bytes.zero(8)?])}, @state.processors[1..]]})?),
      Variant(name: "short interrupt controller", data: format.encode({...state, platform: {...state.platform, interrupt_chips: [chip[..-8] for chip in state.platform.interrupt_chips]}})?),
      Variant(name: "no interrupt controller", data: format.encode({...state, platform: {...state.platform, interrupt_chips: []}})?),
      Variant(name: "no processor", data: format.encode({...state, processors: []})?),
      Variant(name: "one processor more", data: format.encode({...state, processors: [@state.processors, {...first, id: state.processors.len()}]})?),
    ])
    "version" => Ok([Variant(name: f"version {version}", data: patched(whole, VERSION_AT, bytes.pack_le(version, 4)?)) for version in [0, format.VERSION + 1, 4294967295]])
    "unknown" => Ok([
      Variant(name: "unknown device", data: format.encode({...state, devices: [@state.devices, format.Device(id: "ghost", kind: "ghost", state: b"")]})?),
      Variant(name: "more payload", data: sealed(whole, bytes.concat([whole[PAYLOAD_AT..], b"\x00"]))?),
      Variant(name: "less payload", data: sealed(whole, whole[PAYLOAD_AT..-1])?),
      Variant(name: "other magic", data: patched(whole, 0, b"XVMMDATA")),
      Variant(name: "nonzero padding", data: patched(whole, VERSION_AT + 4, b"\x01")),
    ])
    else => fail f"no change {change}"
  }
}

let whole = fp"state".read_bytes()?
let state = format.decode(whole)?
# The changes below prove nothing unless an unchanged state survives the same way.
let all = [Variant(name: "written again", data: format.encode(state)?), @variants(args[0], whole)?]
for index in range(all.len()) {
  fp"state.{index}".write(all[index].data)
  print all[index].name
}
