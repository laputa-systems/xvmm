##! Writes the operation list of the probe guest and reads its report.
##!
##! The guest runs the operations in order and labels each result with the index
##! of its operation. See guest/probe.c for the machine side.

## One operation. data is copied into the image and addressed by the guest.
export type Op = {code: Int, width: Int = 0, a: Int = 0, b: Int = 0, c: Int = 0, data: Bytes = b""}

const MAX_OPERATIONS = 2048
const HEADER = 32
const RECORD = 32
const BLOB_AT = 65568
const BLOB_SIZE = 131072

## Memory the probe never uses itself: from 16 MiB up.
export const SCRATCH = 16777216

## The first serial port.
export const COM1 = 1016

## The vectors the probe's scripts use for devices and timers.
export const VECTOR = 64

## Prints a message.
export pure say(message: Str) -> Op { Op(code: 1, data: bytes.from_text(message)) }

## Reads memory or a device register.
export pure read(address: Int, width = 4) -> Op { Op(code: 2, width:, a: address) }

## Writes memory or a device register.
export pure write(address: Int, value: Int, width = 4) -> Op { Op(code: 3, width:, a: address, b: value) }

## Reads a port, up to three times before anything is printed.
export pure port_in(port: Int, width = 1, times = 1) -> Op { Op(code: 4, width:, a: port, b: times) }

## Writes an I/O port.
export pure port_out(port: Int, value: Int, width = 1) -> Op { Op(code: 5, width:, a: port, b: value) }

## Reports the bytes of a range.
export pure dump(address: Int, length: Int) -> Op { Op(code: 6, a: address, b: length) }

## Stores data in guest memory.
export pure copy(address: Int, data: Bytes) -> Op { Op(code: 7, a: address, data:) }

## Fills a range with one byte.
export pure fill(address: Int, length: Int, byte: Int) -> Op { Op(code: 8, a: address, b: length, c: byte) }

## Waits until the value at address equals value; reports ok or timeout.
export pure wait_memory(address: Int, value: Int, width = 2, ms = 2000) -> Op {
  Op(code: 9, width:, a: address, b: value, c: ms)
}

## Waits until the value at address is no longer value.
export pure wait_change(address: Int, value: Int, width = 2, ms = 2000) -> Op {
  Op(code: 36, width:, a: address, b: value, c: ms)
}

## Waits until two places hold the same value; reports only a timeout.
export pure wait_same(first: Int, second: Int, width = 2, ms = 2000) -> Op {
  Op(code: 38, width:, a: first, b: second, c: ms)
}

## Waits until the 16-bit count at address reached count; reports ok or timeout.
export pure wait_reach(address: Int, count: Int, ms = 2000) -> Op { Op(code: 41, a: address, b: count, c: ms) }

## Copies guest memory.
export pure move(to: Int, from: Int, length: Int) -> Op { Op(code: 40, a: to, b: from, c: length) }

## Routes an I/O interrupt to a vector; level selects level triggering.
export pure route(gsi: Int, vector = VECTOR, level = false) -> Op {
  Op(code: 10, a: gsi, b: vector, c: if level { 32768 } else { 0 })
}

## Reports how often a vector was delivered.
export pure irq_count(vector = VECTOR) -> Op { Op(code: 11, a: vector) }

## Waits until a vector was delivered count times; reports ok or timeout.
export pure irq_wait(count = 1, vector = VECTOR, ms = 2000) -> Op { Op(code: 12, a: vector, b: count, c: ms) }

## Forgets the deliveries of a vector.
export pure irq_clear(vector = VECTOR) -> Op { Op(code: 35, a: vector) }

## Reports the four registers of a CPUID leaf.
export pure cpuid(leaf: Int, sub = 0) -> Op { Op(code: 13, a: leaf, b: sub) }

## Reports the masked bits of one register, counted from EAX, of a CPUID leaf.
export pure cpuid_bits(leaf: Int, register: Int, mask: Int) -> Op { Op(code: 39, width: register, a: leaf, c: mask) }

## Reports a model-specific register.
export pure rdmsr(index: Int) -> Op { Op(code: 14, a: index) }

## Writes a model-specific register.
export pure wrmsr(index: Int, value: Int) -> Op { Op(code: 15, a: index, b: value) }

## Waits without giving up the processor.
export pure pause(ms: Int) -> Op { Op(code: 16, a: ms) }

## Asks the keyboard controller for a reset.
export pure reset() -> Op { Op(code: 17) }

## Causes a triple fault.
export pure triple_fault() -> Op { Op(code: 18) }

## Halts the processor for good.
export pure halt() -> Op { Op(code: 19) }

## Reports the next byte from the serial port, or timeout.
export pure serial_read(ms = 5000) -> Op { Op(code: 20, a: ms) }

## Reports the FNV-1a hash of a range.
export pure checksum(address: Int, length: Int) -> Op { Op(code: 21, a: address, b: length) }

## Reports ok when a range holds only zeros.
export pure check_zero(address: Int, length: Int) -> Op { Op(code: 22, a: address, b: length) }

## Starts the local APIC timer with an initial count of bus ticks.
export pure timer(ticks: Int, vector = VECTOR, periodic = false) -> Op {
  Op(code: 23, a: ticks, b: vector, c: if periodic { 1 } else { 0 })
}

## Starts another processor; reports ok or timeout.
export pure start_cpu(id: Int) -> Op { Op(code: 24, a: id) }

## Makes a started processor add one to a counter count times.
export pure run_cpu(id: Int, address: Int, count: Int) -> Op { Op(code: 25, a: id, b: address, c: count) }

## Reports the boot protocol, command line, initial disk and memory map.
export pure info() -> Op { Op(code: 26) }

## Runs the operations from index first again, times more times.
export pure repeat(first: Int, times: Int) -> Op { Op(code: 27, a: first, b: times, data: b"\x00") }

## Stores the time stamp counter.
export pure tsc(address: Int) -> Op { Op(code: 28, a: address) }

## Reports ok when the first of two stored numbers is not after the second.
export pure ordered(first: Int, second: Int) -> Op { Op(code: 29, a: first, b: second) }

## Reports ok when memory holds the data.
export pure match_bytes(address: Int, data: Bytes) -> Op { Op(code: 30, a: address, data:) }

## Adds to a counter atomically.
export pure add(address: Int, amount = 1) -> Op { Op(code: 31, a: address, b: amount) }

## Reports the ID of the running processor.
export pure processor() -> Op { Op(code: 32) }

## Fills memory with a sequence that depends on the address and the seed.
export pure pattern(address: Int, length: Int, seed: Int) -> Op { Op(code: 33, a: address, b: length, c: seed) }

## Reports ok when a range holds the sequence that pattern wrote.
export pure check_pattern(address: Int, length: Int, seed: Int) -> Op { Op(code: 34, a: address, b: length, c: seed) }

## Reads a 64-bit address from a device into a base register of the probe.
export pure load_base(index: Int, address: Int, mask = 9223372036854775792) -> Op { Op(code: 37, a: index, b: address, c: mask) }

## An address relative to a base register, for any operation that takes one.
export pure from_base(index: Int, offset: Int) -> Int { 4611686018427387904 + index * 72057594037927936 + offset }

## Builds the image that runs the operations. uart is the script's reserved
## word: the AArch64 probe reads its serial port base from it.
export pure image(template: Bytes, script_at: Int, operations: List[Op], uart: Int = 0) -> Result[Bytes, Error] {
  fail "too many operations" unless operations.len() <= MAX_OPERATIONS
  var records: List[Bytes] = []
  var blob: List[Bytes] = []
  var used = 0
  var index = 0
  for op in operations {
    # These operations name their data by its offset in the image.
    let a = if op.code == 1 { used } else { op.a }
    let b = if op.code == 1 { op.data.len() } else if op.code in [7, 30] { used } else { op.b }
    let c = if op.code in [7, 30] { op.data.len() } else if op.code == 27 { used } else { op.c }
    records += [bytes.pack_le(op.code, 2)?, bytes.pack_le(op.width, 2)?, bytes.pack_le(index, 4)?,
                bytes.pack_signed(a, 8, "little")?, bytes.pack_signed(b, 8, "little")?, bytes.pack_signed(c, 8, "little")?]
    blob += [op.data]
    used += op.data.len()
    index += 1
  }
  fail "too much script data" unless used <= BLOB_SIZE
  let head = bytes.concat([bytes.zero(16)?, bytes.pack_le(operations.len(), 8)?, bytes.pack_le(uart, 8)?, @records])
  Ok(bytes.concat([
    template[0..script_at], head, template[script_at + head.len()..script_at + BLOB_AT], bytes.concat(blob),
    template[script_at + BLOB_AT + used..],
  ]))
}
