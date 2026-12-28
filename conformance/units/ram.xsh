##! Guest memory without a guest: ram.xsh -- CASE.

use contracts.layout
use driver
use memory.guest
use told

const PAGE = 4096
const MIB = 1048576
const GIB = 1073741824
const LARGEST = 9223372036854775807

let ram = driver.memory()?
let size = ram.size
let sample = driver.pattern(1, 64)?

match args[0] {
  "overflow" => {
    print f"inside {told.number(guest.locate(ram.ranges, 4096, 16))}"
    for {address, length} in [
      {address: LARGEST, length: 1}, {address: LARGEST, length: LARGEST}, {address: 1, length: LARGEST}, {address: 0, length: LARGEST},
      {address: -1, length: 1}, {address: -1, length: 2}, {address: 4096, length: -1}, {address: -4096, length: -4096}, {address: size - 1, length: LARGEST},
    ] { print f"{address} {length}: {told.number(guest.locate(ram.ranges, address, length))}" }
    print f"read {told.bytes_as(guest.read(ram, LARGEST - 3, 8), b"")}"
    print f"write {told.done(guest.write(ram, LARGEST - 3, sample))}"
  }
  "edge" => {
    print f"last bytes {told.done(guest.write(ram, size - 64, sample))} {told.bytes_as(guest.read(ram, size - 64, 64), sample)}"
    print f"first bytes {told.done(guest.write(ram, 0, sample))} {told.bytes_as(guest.read(ram, 0, 64), sample)}"
    print f"all {told.number(guest.locate(ram.ranges, 0, size))}"
    print f"all and one {told.number(guest.locate(ram.ranges, 0, size + 1))}"
    print f"one past {told.number(guest.locate(ram.ranges, size, 1))}"
    print f"across {told.bytes_as(guest.read(ram, size - 32, 64), b"")} {told.done(guest.write(ram, size - 32, sample))}"
    print f"kept {told.bytes_as(guest.read(ram, size - 64, 64), sample)}"
  }
  "hole" => {
    for bytes_of_ram in [128 * MIB, 3 * GIB, 3 * GIB + PAGE, 4 * GIB, 8 * GIB] {
      print f"{bytes_of_ram}: {([f"{range.start}+{range.length}@{range.offset}" for range in guest.ranges(bytes_of_ram)]).join(" ")}"
    }
    let ranges = guest.ranges(4 * GIB)
    for {address, length} in [
      {address: 3 * GIB - 8, length: 8}, {address: 3 * GIB - 8, length: 9}, {address: 3 * GIB, length: 1}, {address: layout.MMIO_DEVICES, length: 4},
      {address: 4 * GIB - 1, length: 1}, {address: 4 * GIB - 1, length: 2}, {address: 4 * GIB, length: 1}, {address: 5 * GIB - 1, length: 1},
      {address: 5 * GIB - 1, length: 2}, {address: 3 * GIB - 8, length: GIB + 16},
    ] { print f"{address} {length}: {told.number(guest.locate(ranges, address, length))}" }
  }
  "alignment" => {
    for address in [1, 4095, 8190, 65537, size - 129] {
      let data = driver.pattern(address % 200, 129)?
      print f"{address} {told.done(guest.write(ram, address, data))} {told.bytes_as(guest.read(ram, address, 129), data)}"
      print f"inner {told.bytes_as(guest.read(ram, address + 1, 7), data[1..8])}"
    }
  }
  "permissions" => {
    # RAM is not executable or shared with a device window, and a window is no RAM.
    for address in [layout.MMIO_DEVICES, layout.PCI_CONFIG, layout.IOAPIC, layout.LOCAL_APIC, layout.TSS] {
      print f"{address} {told.bytes_as(guest.read(ram, address, 4), b"")} {told.done(guest.write(ram, address, b"abcd"))}"
      print f"with high memory {told.number(guest.locate(guest.ranges(8 * GIB), address, 4))}"
    }
    print f"memory {told.done(guest.write(ram, PAGE, sample))}"
  }
  "lifetime" => {
    guest.write(ram, 0, sample)
    ram.map.close()
    print f"after close {told.bytes_as(guest.read(ram, 0, 64), sample)} {told.done(guest.write(ram, 0, sample))}"
    let before = [entry.name for entry in fs.children(p".")?]
    let next = driver.memory()?
    print f"no file stays {[entry.name for entry in fs.children(p".")?] == before}"
    print f"next {told.bytes_as(guest.read(next, 0, 64), bytes.zero(64)?)}"
  }
  "zero" => {
    var clean = true
    for block in range(size / MIB) { if guest.read(ram, block * MIB, MIB)? != bytes.zero(MIB)? { clean = false } }
    print f"zero {clean}"
    print f"size {size} {ram.map.length()?}"
  }
  "isolation" => {
    let other = driver.memory()?
    guest.write(ram, 0, sample)
    guest.write(other, size - 64, sample)
    print f"first {told.bytes_as(guest.read(ram, 0, 64), sample)} {told.bytes_as(guest.read(ram, size - 64, 64), bytes.zero(64)?)}"
    print f"second {told.bytes_as(guest.read(other, 0, 64), bytes.zero(64)?)} {told.bytes_as(guest.read(other, size - 64, 64), sample)}"
  }
  "mutation" => {
    guest.write(ram, PAGE, sample)
    let copy = guest.read(ram, PAGE, 64)?
    guest.write(ram, PAGE, bytes.zero(64)?)
    print f"copy {copy == sample}"
    print f"memory {told.bytes_as(guest.read(ram, PAGE, 64), bytes.zero(64)?)}"
  }
  else => { exit 2 }
}
