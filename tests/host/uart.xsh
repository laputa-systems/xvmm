use devices.serial.uart

let idle = uart.Uart()
let enabled = uart.write(idle, 1, 3)
assert enabled.line_level == true
let rx = uart.received(enabled.state, b"x")
let first = uart.read(rx.state, 2)
assert first.value == b"\xc4" and first.state.transmit_pending
let taken = uart.read(first.state, 0)
assert taken.value == b"x" and taken.line_level == null
let ack = uart.read(taken.state, 2)
assert ack.value == b"\xc2" and ack.line_level == false
assert uart.read(ack.state, 2).value == b"\xc1"
let loaded = uart.received(idle, bytes.zero(65)?).state
assert loaded.input.len() == 64 and uart.room(loaded) == 0
let loopback = uart.write(idle, 4, 16).state
assert uart.received(loopback, b"drop").state == loopback
var state = loopback
for index in range(65) {
  let sent = uart.write(state, 0, index)
  assert sent.output == b""
  state = sent.state
}
assert state.input.len() == 64 and state.input[63..] == b"?"
print "UART priority, acknowledgement, FIFO and loopback controls passed"
