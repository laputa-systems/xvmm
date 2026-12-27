##! The far end of a TAP interface. Standard input holds one frame per line in
##! base64 to send to the guest, or "down" or "up" for the link. Every frame of the
##! guest goes to standard output in the same form, after a line that says that the
##! interface is being watched.

const TAP = "tap0"
const INDEX = 2

let socket = linux.socket(17, 3, protocol: 768)?
linux.bind(socket, bytes.concat([bytes.pack_le(17, 2)?, b"\x00\x03", bytes.pack_le(INDEX, 4)?, bytes.zero(12)?]))
unix.write_all_fd(1, b"listening\n")
var pending = ""
while true {
  for ready in unix.poll_fds([{fd: 0, events: ["readable"]}, {fd: socket, events: ["readable"]}])? {
    if ready.fd == socket {
      # The socket reports an error once when the link goes down.
      if let Ok(frame) = unix.read_fd(socket, 65536) { unix.write_all_fd(1, bytes.from_text(f"{frame.base64()}\n")) }
      continue
    }
    let part = unix.read_fd(0, 65536)?
    exit 0 when part.is_empty()
    let lines = f"{pending}{part.decode_lossy()}".split("\n")
    for line in lines[..-1] {
      match line {
        "down" => linux.link_down(TAP)?
        "up" => linux.link_up(TAP)?
        else => { unix.write_all_fd(socket, line.base64_decode()?) }
      }
    }
    pending = lines[-1]
  }
}
