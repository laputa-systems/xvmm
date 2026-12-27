##! The part of the i8042 keyboard controller a guest uses to reset the machine.

use contracts.device

const RESET = 254
const STATUS_READY = 16

## The controller has no state yet: it reports an empty output buffer.
export type Keyboard = {output: Bytes = b""}

## Reads the data port (0) or the status port (4).
export pure read(keyboard: Keyboard, port: Int) -> Result[device.Access[Keyboard], Error] {
  let value = bytes.from_ints([if port == 4 { STATUS_READY } else { 0 }])?
  Ok({state: keyboard, value, output: b"", action: device.Continue, line_level: null})
}

## Writes the data port (0) or the command port (4).
export pure write(keyboard: Keyboard, port: Int, value: Int) -> device.Access[Keyboard] {
  let action = if port == 4 and value == RESET { device.Reset } else { device.Continue }
  {state: keyboard, value: b"", output: b"", action, line_level: null}
}
