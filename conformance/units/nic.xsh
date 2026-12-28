##! What the network device makes of frames no driver should send.

use contracts.machine
use devices.net.nic
use driver
use memory.guest
use virtio.queue.ring

const TRANSMIT = 1
const HEADER = 12
const LARGEST = 65562
const A = driver.DATA
const B = driver.DATA + 131072

let ram = driver.memory()?
# A file in place of the TAP interface keeps every frame the device sends.
p"wire".write("")
let wire = unix.open_fd(p"wire", write: true)?
let device = nic.Nic(interface: machine.NetworkInterface(id: "net", tap: "none", mac: null), tap: wire, accepted: 0)
let idle = ring.Queue(size: 16, ready: true, descriptors: 98304, driver: 106496, device: 114688)

type Attempt = {name: Str, pieces: List[driver.Piece]}

pure frame(seed: Int, length: Int) -> Result[Bytes] { Ok(bytes.concat([bytes.zero(HEADER)?, driver.pattern(seed, length)?])) }

guest.write(ram, A, frame(1, 60)?)
guest.write(ram, B, frame(2, 70000)?)
let attempts = [
  Attempt(name: "good", pieces: [driver.Piece(address: A, length: HEADER + 60)]),
  Attempt(name: "good in two", pieces: [driver.Piece(address: A, length: HEADER), driver.Piece(address: A + HEADER, length: 60)]),
  Attempt(name: "nothing", pieces: [driver.Piece(address: B, length: 0)]),
  Attempt(name: "half a header", pieces: [driver.Piece(address: B, length: 6)]),
  Attempt(name: "too long", pieces: [driver.Piece(address: B, length: LARGEST + 1)]),
  Attempt(name: "outside RAM", pieces: [driver.Piece(address: B, length: HEADER), driver.Piece(address: ram.size, length: 60)]),
  Attempt(name: "across the end", pieces: [driver.Piece(address: ram.size - 30, length: 60)]),
  Attempt(name: "for the device to write", pieces: [driver.Piece(address: B, length: HEADER + 60, writable: true)]),
  Attempt(name: "good again", pieces: [driver.Piece(address: A, length: HEADER + 60)]),
]
var current = device
var queues = [idle, driver.queue()]
var sent = b""
for number in range(attempts.len()) {
  driver.chain(ram, 0, attempts[number].pieces)
  driver.offer(ram, number, [0])
  let done = nic.notify(current, queues, ram, TRANSMIT)?
  current = done.device
  queues = done.queues
  let now = p"wire".read_bytes()?
  let more = now[sent.len()..]
  sent = now
  let what = if more.is_empty() { "not sent" } else if driver.pattern(1, 60)? == more[HEADER..] { "sent" } else { f"sent {more.len()} other bytes" }
  print f"{attempts[number].name}: {what}, used {driver.used(ram, number, 1)?}"
}
