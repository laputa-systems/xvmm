##! How the monitor reads the structures KVM shares with it.

use host.kvm
use told

pure field(value: Int, width: Int) -> Result[Bytes] { bytes.pack_le(value, width) }

pure shown(exit: Result[kvm.Exit, Error]) -> Str {
  match exit {
    Ok(reason) => match reason {
      kvm.PortRead(access) => f"port read {access.port} {access.width}x{access.count} at {access.data_at}"
      kvm.PortWrite(access) => f"port write {access.port} {access.width}x{access.count} {access.data.hex()}"
      kvm.MemoryRead(access) => f"memory read {access.address} {access.width}"
      kvm.MemoryWrite(access) => f"memory write {access.address} {access.data.hex()}"
      kvm.Halted => "halted"
      kvm.Shutdown => "shutdown"
      kvm.Failed(_) => "failed"
      kvm.Running => "running"
    }
    Err(problem) => told.fault(problem)
  }
}

let file = fs.open_file(p"page", create: true)?
file.resize(12288)
let page = fs.map_shared(file, 12288)?

proc exit(reason: Int, body: Bytes) -> Result[Str] {
  page.write_at(0, bytes.zero(64)?)
  page.write_at(8, field(reason, 4)?)
  page.write_at(32, body)
  Ok(shown(kvm.decode(page)))
}

page.write_at(4096, b"\x11\x22\x33\x44\x55\x66\x77\x88")
print (exit(2, bytes.concat([b"\x01", field(1, 1)?, field(1016, 2)?, field(3, 4)?, field(4096, 8)?]))?)
print (exit(2, bytes.concat([b"\x01", field(2, 1)?, field(65534, 2)?, field(4, 4)?, field(4096, 8)?]))?)
print (exit(2, bytes.concat([b"\x00", field(4, 1)?, field(3324, 2)?, field(1, 4)?, field(4096, 8)?]))?)
print (exit(6, bytes.concat([field(3221229648, 8)?, b"\x0b\x00\x00\x00\x99\x99\x99\x99", field(4, 4)?, b"\x01"]))?)
print (exit(6, bytes.concat([field(4005560320, 8)?, bytes.zero(8)?, field(8, 4)?, b"\x00"]))?)
for reason in [5, 8, 9, 17, 0, 1, 255] { print f"{reason}: {exit(reason, bytes.zero(32)?)?}" }

print f"interface {told.done(kvm.require_interface(12, 1, 1, 12288))}"
for {version, memory, immediate, length} in [
  {version: 11, memory: 1, immediate: 1, length: 12288}, {version: 13, memory: 1, immediate: 1, length: 12288}, {version: 12, memory: 0, immediate: 1, length: 12288},
  {version: 12, memory: 1, immediate: 0, length: 12288}, {version: 12, memory: 1, immediate: 1, length: 100}, {version: 12, memory: 1, immediate: 1, length: 6000},
] { print f"{version} {memory} {immediate} {length}: {told.done(kvm.require_interface(version, memory, immediate, length))}" }
