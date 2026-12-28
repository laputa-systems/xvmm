##! The 16550A serial port behind COM1, without the FIFO's trigger levels.

use contracts.device

const RECEIVED = 1
const RECEIVER_IDLE = 96
const LOOPBACK = 16
const FIFO_SIZE = 64

## Registers and queued bytes of a 16550A.
export type Uart = {
  interrupt_enable: Int = 0,
  line_control: Int = 3,
  modem_control: Int = 8,
  scratch: Int = 0,
  divisor: Int = 12,
  input: Bytes = b"",
  transmit_pending: Bool = false,
}

## The port after an access, with what the access asks of the machine.
export type Step = device.Access[Uart]

## Whether the port asks for an interrupt.
export pure pending(uart: Uart) -> Bool {
  (uart.interrupt_enable % 2 == 1 and uart.input.len() > 0) or (uart.interrupt_enable / 2 % 2 == 1 and uart.transmit_pending)
}

pure step(before: Uart, after: Uart, value = b"", output = b"") -> Step {
  let level = pending(after)
  {state: after, value, output, action: device.Continue, line_level: if level != pending(before) { level } else { null }}
}

## Reads a register, 0 to 7.
export pure read(uart: Uart, register: Int) -> Step {
  let latch = uart.line_control >= 128
  match register {
    0 => {
      if latch { return step(uart, uart, value: byte(uart.divisor % 256)) }
      if uart.input.is_empty() { return step(uart, uart, value: byte(0)) }
      step(uart, {...uart, input: uart.input[1..]}, value: uart.input[0..1])
    }
    1 => step(uart, uart, value: byte(if latch { uart.divisor / 256 } else { uart.interrupt_enable }))
    2 => {
      let receiving = uart.interrupt_enable % 2 == 1 and uart.input.len() > 0
      if receiving { return step(uart, uart, value: byte(196)) }
      if uart.transmit_pending { return step(uart, {...uart, transmit_pending: false}, value: byte(194)) }
      step(uart, uart, value: byte(193))
    }
    3 => step(uart, uart, value: byte(uart.line_control))
    4 => step(uart, uart, value: byte(uart.modem_control))
    5 => step(uart, uart, value: byte(RECEIVER_IDLE + (if uart.input.is_empty() { 0 } else { RECEIVED })))
    6 => step(uart, uart, value: byte(176))
    else => step(uart, uart, value: byte(uart.scratch))
  }
}

## Writes a register, 0 to 7.
export pure write(uart: Uart, register: Int, value: Int) -> Step {
  let latch = uart.line_control >= 128
  match register {
    0 => {
      if latch { return step(uart, {...uart, divisor: uart.divisor / 256 * 256 + value}) }
      if uart.modem_control / LOOPBACK % 2 == 1 { return enqueue(uart, byte(value)) }
      step(uart, {...uart, transmit_pending: uart.transmit_pending or uart.interrupt_enable / 2 % 2 == 1}, output: byte(value))
    }
    1 => {
      if latch { return step(uart, {...uart, divisor: uart.divisor % 256 + 256 * value}) }
      step(uart, {...uart, interrupt_enable: value % 16, transmit_pending: uart.transmit_pending or value / 2 % 2 == 1})
    }
    3 => step(uart, {...uart, line_control: value})
    4 => step(uart, {...uart, modem_control: value})
    7 => step(uart, {...uart, scratch: value})
    else => step(uart, uart)
  }
}

## How many bytes the port can take from the host now, never less than none.
export pure room(uart: Uart) -> Int {
  if uart.input.len() >= FIFO_SIZE { 0 } else { FIFO_SIZE - uart.input.len() }
}

## Queues bytes from the host for the guest. In loopback they are dropped, and no
## more are kept than the port has room for.
export pure received(uart: Uart, data: Bytes) -> Step {
  if uart.modem_control / LOOPBACK % 2 == 1 { return step(uart, uart) }
  enqueue(uart, data)
}

pure enqueue(uart: Uart, data: Bytes) -> Step {
  let space = room(uart)
  if space == 0 or data.is_empty() { return step(uart, uart) }
  let take = if data.len() > space { space } else { data.len() }
  step(uart, {...uart, input: bytes.concat([uart.input, data[0..take]])})
}

pure byte(value: Int) -> Bytes { bytes.from_ints([value % 256]) ?? b"" }
