##! A guest that shuts a connection down keeps the bytes the host has not read yet.

use contracts.machine
use devices.vsock.vsock
use driver
use memory.guest
use virtio.queue.ring

proc send(ram: guest.Memory, socket: vsock.Vsock, op: Int, flags = 0, data = b"") -> Result[vsock.Vsock, Error] {
  let wire = bytes.concat([
    bytes.pack_le(10, 8)?, bytes.pack_le(2, 8)?, bytes.pack_le(7, 4)?, bytes.pack_le(9, 4)?,
    bytes.pack_le(data.len(), 4)?, bytes.pack_le(1, 2)?, bytes.pack_le(op, 2)?,
    bytes.pack_le(flags, 4)?, bytes.zero(8)?, data,
  ])
  guest.write(ram, driver.DATA, wire)
  driver.descriptor(ram, 0, driver.DATA, wire.len())
  driver.offer(ram, 0, [0])
  let blank = ring.Queue()
  Ok(vsock.notify(socket, [blank, driver.queue(), blank], ram, 1)?.device)
}

# Fills the socket, and returns the bytes that took.
proc fill(fd: Int) -> Result[Int, Error] {
  let window = bytes.zero(65536)?
  var filled = 0
  for _ in range(2048) {
    match unix.write_fd(fd, window) {
      Ok(n) => { filled += n }
      Err(problem) => { assert problem.errno == 11 or problem.errno == 35; break }
    }
  }
  Ok(filled)
}

# A guest that sent its last bytes to a full socket and shut down.
proc stall(ram: guest.Memory, model: vsock.Vsock, host: Int) -> Result[vsock.Vsock, Error] {
  let connection = vsock.Connection(guest_port: 7, host_port: 9, fd: host)
  let stalled = send(ram, {...model, connections: [connection]}, 5, data: b"last bytes")?
  send(ram, stalled, 4, flags: 3)
}

let ram = driver.memory()?
defer ram.map.close()?
let path = fp"{env.get("HOME")?}/.s/vsock-{random.secure_bytes(8)?.hex()}"
path.parent().mkdir(parents: true)
let model = vsock.open(machine.Vsock(guest_cid: 10, path:))?
defer vsock.close(model)?
let client = unix.connect_stream(path, 1s)?
defer unix.close_fd(client)?
let host = unix.accept_stream(model.listener, 1s)?
var filled = fill(host)?
let ended = stall(ram, model, host)?
assert ended.connections[0].outgoing == b"last bytes"
while filled > 0 { filled -= unix.read_fd(client, filled)?.len() }
let blank = ring.Queue()
let done = vsock.ready(ended, [blank, blank, blank], ram, host, ["writable"])?.device
assert done.connections.is_empty() and done.pending[-1].kind == vsock.Reset
assert unix.read_fd(client, 64)? == b"last bytes"
assert unix.read_fd(client, 64)? == b""

# A host that closes without reading ends the connection, not a busy loop.
let gone = unix.connect_stream(path, 1s)?
let open = unix.accept_stream(model.listener, 1s)?
let _ = fill(open)?
let waiting = stall(ram, model, open)?
unix.close_fd(gone)?
let events = unix.poll_fds([{fd: item.fd, events: item.events} for item in vsock.interests(waiting, [])], timeout: 1s)?
assert events.len() == 1 and events[0].fd == open
let closed = vsock.ready(waiting, [blank, blank, blank], ram, open, events[0].events)?.device
assert closed.connections.is_empty() and closed.pending[-1].kind == vsock.Reset
print "unread bytes survive a full shutdown"
