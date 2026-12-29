##! Re-encode only the manifest and state. The host supplies the original extents.

use snapshot.state.format

pure unsupported(features: Bytes) -> Result[Bytes] {
  for index in range(bytes.unpack_le(features, 4)?) {
    let leaf = 8 + 40 * index
    if bytes.unpack_le(features, 8, offset: leaf)? == 7 {
      # Leaf 7, subleaf 0, EDX bit 24 requires AMX tiles.
      let at = leaf + 24
      let edx = bytes.unpack_le(features, 4, offset: at)?
      let changed = edx.bit_or(16777216)
      fail "host already advertises AMX tiles" if changed == edx
      return Ok(bytes.concat([features[..at], bytes.pack_le(changed, 4)?, features[at + 4..]]))
    }
  }
  fail "missing CPUID leaf 7"
}

proc variant(name: Str, header: Bytes, state: format.State) -> Result[Unit] {
  let encoded = format.encode(state)?
  let prefix = bytes.concat([header[..32], bytes.pack_le(encoded.len(), 8)?, header[40..80]])
  let checksum = hash.sha256(bytes.concat([prefix, encoded])).base64().base64_decode()?
  fp"{name}".write(bytes.concat([prefix, checksum, encoded]))
  print $name
}

let a = p"a".read_bytes()?
let b = p"b".read_bytes()?
let source = format.decode(a[112..])?
let cpu = source.processors[0]
let records = source.devices
let drive = records[3]
let bad = {...drive, state: bytes.concat([drive.state[..8], bytes.zero(32)?, drive.state[40..]])}
let transport = {...records[2], state: bytes.zero(records[2].state.len())?}
variant("control", a, source)?
variant("memory", a, {...source, memory_digest: bytes.zero(32)?.hex()})?
variant("drive", a, {...source, devices: [@records[..3], bad, @records[4..]]})?
variant("mixed", a, format.decode(b[112..])?)?
variant("cpu", a, {...source, processors: [{...cpu, features: unsupported(cpu.features)?}]})?
variant("transport", a, {...source, devices: [@records[..2], transport, @records[3..]]})?
