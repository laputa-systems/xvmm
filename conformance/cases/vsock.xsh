##! The socket device: streams between guest ports and Unix sockets.

use guest
use probe
use session
use socket
use virtio

proc begin(kit: guest.Kit, operations: List[probe.Op]) -> Result[session.Session] {
  guest.prepare(kit, [@socket.start()?, probe.say("ready"), @operations])
  (kit.dir / "v.sock").remove(missing_ok: true)
  let running = guest.start(kit, guest.Machine(vsock: true))?
  let _ = session.play(running, [session.Await("ready")])?
  Ok(running)
}

# Reads until length bytes came, the stream ended or nothing came for a second.
proc take(fd: Int, length: Int) -> Result[Str] {
  var data = b""
  while data.len() < length {
    if unix.poll_fds([{fd, events: ["readable"]}], timeout: 1s)?.is_empty() { return Ok(f"silence after {data.len()}") }
    let part = unix.read_fd(fd, length - data.len()) ?? b""
    if part.is_empty() { return Ok(f"end after {data.len()}") }
    data = bytes.concat([data, part])
  }
  Ok(data.base64())
}

proc exactly(fd: Int, expected: Bytes) -> Result[Str] {
  let got = take(fd, expected.len())?
  Ok(if got == expected.base64() { "data ok" } else if " after " in got { got } else { "other data" })
}

proc dial(kit: guest.Kit, line: Str) -> Result[Int] {
  let fd = unix.connect_stream(kit.dir / "v.sock", 1s)?
  unix.write_all_fd(fd, bytes.from_text(line))
  Ok(fd)
}

# The answer to a CONNECT line without the port the monitor chose.
proc accepted(fd: Int) -> Result[Str] {
  var line = ""
  while !line.ends_with("\n") {
    let part = take(fd, 1)?
    if " after " in part { return Ok(f"{line}{part}") }
    line += part.base64_decode()?.decode_lossy()
  }
  Ok(if line.starts_with("OK ") and line.trim()[3..].parse_int()? > 0 { "accepted" } else { line.trim() })
}

proc answer(listener: Int) -> Result[Int?] {
  match unix.accept_stream(listener, 1s) {
    Ok(fd) => Ok(fd)
    Err(_) => Ok(null)
  }
}

proc host(kit: guest.Kit) -> Result[Str] {
  let there = guest.nonce()?
  let back = guest.nonce()?
  let running = begin(kit, [
    virtio.get(0, 8), virtio.get(0, 256), @socket.received(1), @socket.send(1, socket.Packet(kind: socket.RESPONSE, port: 52), answers: 1)?,
    @socket.received(2), socket.check(2, there), @socket.send(2, socket.Packet(kind: socket.DATA, port: 52, data: back, taken: 16), answers: 1)?,
    probe.say("second"), @socket.received(3), @socket.send(3, socket.Packet(kind: socket.RESET, port: 53), answers: 3)?, probe.say("third"), @socket.quiet(3),
  ])?
  let first = dial(kit, "CONNECT 52\n")?
  var lines = [accepted(first)?]
  unix.write_all_fd(first, there)
  lines += [exactly(first, back)?]
  let _ = session.play(running, [session.Await("second")])?
  let second = dial(kit, "CONNECT 53\n")?
  lines += [accepted(second)?]
  let _ = session.play(running, [session.Await("third")])?
  let others = collect { for line in ["HELLO 52\n", "CONNECT\n", "CONNECT x\n", "CONNECT 4294967296\n"] { yield dial(kit, line)? } }
  for fd in others { lines += [accepted(fd)?] }
  lines += [guest.finish(running)?]
  for fd in [first, second, @others] { unix.close_fd(fd) }
  Ok(lines.join("\n"))
}

proc client(kit: guest.Kit) -> Result[Str] {
  let there = guest.nonce()?
  let back = guest.nonce()?
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  let running = begin(kit, [
    @socket.send(1, socket.Packet(kind: socket.REQUEST))?, @socket.received(1), @socket.send(2, socket.Packet(kind: socket.DATA, data: there))?,
    @socket.received(2), socket.check(2, back),
    @socket.send(3, socket.Packet(kind: socket.REQUEST, port: 1001, peer: 5001))?, @socket.received(3), @socket.quiet(3),
  ])?
  guard let fd = answer(listener)? else { fail "the monitor did not connect" }
  let data = exactly(fd, there)?
  unix.write_all_fd(fd, back)
  let shown = guest.finish(running)?
  unix.close_fd(fd)
  Ok(f"{data}\n{shown}")
}

proc bidirectional(kit: guest.Kit) -> Result[Str] {
  let chunks = [guest.nonce(length: 4096)? for _ in range(4)]
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  let running = begin(kit, [
    @socket.send(1, socket.Packet(kind: socket.REQUEST))?, @socket.received(1), @socket.send(2, socket.Packet(kind: socket.REQUEST, port: 1001))?, @socket.received(2),
    @socket.send(3, socket.Packet(kind: socket.DATA, port: 1001, data: chunks[1]))?, @socket.send(4, socket.Packet(kind: socket.DATA, data: chunks[0]))?,
    @socket.received(3), socket.check(3, chunks[2]), probe.say("next"), @socket.received(4), socket.check(4, chunks[3]),
  ])?
  let peers = [answer(listener)?, answer(listener)?]
  guard let first = peers[0] else { fail "no first connection" }
  guard let second = peers[1] else { fail "no second connection" }
  var lines = [exactly(first, chunks[0])?, exactly(second, chunks[1])?]
  unix.write_all_fd(second, chunks[2])
  lines += session.play(running, [session.Await("next")])?
  unix.write_all_fd(first, chunks[3])
  lines += [guest.finish(running)?]
  for fd in [first, second] { unix.close_fd(fd) }
  Ok(lines.join("\n"))
}

proc eof(kit: guest.Kit) -> Result[Str] {
  let data = guest.nonce()?
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  let running = begin(kit, [
    @socket.send(1, socket.Packet(kind: socket.REQUEST))?, @socket.received(1), @socket.send(2, socket.Packet(kind: socket.DATA, data:))?,
    @socket.send(3, socket.Packet(kind: socket.SHUTDOWN, flags: 3))?, @socket.received(2),
    @socket.send(4, socket.Packet(kind: socket.REQUEST, port: 1001))?, @socket.received(3), probe.say("second"),
    @socket.received(4), @socket.send(5, socket.Packet(kind: socket.RESET, port: 1001))?, @socket.quiet(4),
  ])?
  guard let first = answer(listener)? else { fail "no first connection" }
  var lines = [exactly(first, data)?, take(first, 1)?]
  guard let second = answer(listener)? else { fail "no second connection" }
  lines += session.play(running, [session.Await("second")])?
  unix.close_fd(second)
  lines += [guest.finish(running)?]
  unix.close_fd(first)
  Ok(lines.join("\n"))
}

proc reset(kit: guest.Kit) -> Result[Str] {
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  let running = begin(kit, [
    @socket.send(1, socket.Packet(kind: socket.REQUEST))?, @socket.received(1), @socket.send(2, socket.Packet(kind: socket.RESET))?, @socket.quiet(1),
    @socket.send(3, socket.Packet(kind: socket.DATA, data: b"late"))?, @socket.received(2),
    @socket.send(4, socket.Packet(kind: socket.RESPONSE, port: 1009))?, @socket.received(3), @socket.send(5, socket.Packet(kind: socket.RESET, port: 1010))?,
    @socket.quiet(3), @socket.send(6, socket.Packet(kind: socket.REQUEST))?, @socket.received(4),
  ])?
  guard let first = answer(listener)? else { fail "no first connection" }
  let ended = take(first, 1)?
  let again = if let second = answer(listener)? { unix.close_fd(second)?; "connected again" } else { "no second connection" }
  let shown = guest.finish(running)?
  unix.close_fd(first)
  Ok([ended, again, shown].join("\n"))
}

proc cid(kit: guest.Kit) -> Result[Str] {
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  let request = socket.Packet(kind: socket.REQUEST)
  let running = begin(kit, [
    virtio.get(0, 256), virtio.get(0, 260), @socket.send(1, {...request, source: 4})?, @socket.quiet(0), @socket.send(2, {...request, port: 1001, target: 1})?, @socket.quiet(0),
    @socket.send(3, {...request, port: 1002, target: 7})?, @socket.quiet(0), @socket.send(4, {...request, port: 1003, type: 2})?, @socket.quiet(0),
    @socket.send(5, {...request, port: 1004})?, @socket.received(1), @socket.received(2), @socket.received(3),
  ])?
  let shown = guest.finish(running)?
  guest.prepare(kit, [probe.say("ran")])
  let whole = guest.configuration(guest.Machine(vsock: true))?
  let refused = collect {
    for address in ["3", "-1", "4294967296", "\"3\""] {
      (kit.dir / "v.sock").remove(missing_ok: true)
      yield f"guest_cid {address}: {guest.refusal(guest.from_file(kit, whole.replace("\"guest_cid\":3", with: f"\"guest_cid\":{address}"))?)?}"
    }
  }
  Ok([shown, @refused].join("\n"))
}

proc backpressure(kit: guest.Kit) -> Result[Str] {
  let data = guest.nonce(length: 12288)?
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  let running = begin(kit, [
    # The guest has room for 4 KiB, then for another 4 KiB each time it says so.
    # The host asks for room before each further piece.
    @socket.send(1, socket.Packet(kind: socket.REQUEST, room: 4096))?, @socket.received(1), @socket.received(2), socket.check(2, data[..4096]),
    @socket.received(3), @socket.quiet(3),
    @socket.send(2, socket.Packet(kind: socket.CREDIT, room: 4096, taken: 4096))?, @socket.received(4), socket.check(4, data[4096..8192]), @socket.received(5),
    @socket.send(3, socket.Packet(kind: socket.CREDIT, room: 4096, taken: 8192))?, @socket.received(6), socket.check(6, data[8192..]),
    probe.say("other way"), @socket.send(4, socket.Packet(kind: socket.DATA, data: data, room: 65536, taken: 12288))?,
    @socket.send(5, socket.Packet(kind: 7, room: 65536, taken: 12288))?, @socket.received(7), @socket.received(8), socket.taken(8),
  ])?
  guard let fd = answer(listener)? else { fail "the monitor did not connect" }
  unix.write_all_fd(fd, data)
  var lines = session.play(running, [session.Await("other way")])?
  lines += [exactly(fd, data)?, guest.finish(running)?]
  unix.close_fd(fd)
  Ok(lines.join("\n"))
}

proc cancel(kit: guest.Kit) -> Result[Str] {
  let running = begin(kit, [
    @socket.received(1), probe.say("asked"), probe.serial_read(), @socket.send(1, socket.Packet(kind: socket.RESPONSE, port: 52), answers: 1)?, @socket.received(2),
    @socket.received(3), @socket.send(2, socket.Packet(kind: socket.RESPONSE, port: 53), answers: 3)?, probe.say("open"), probe.pause(60000),
  ])?
  # The first client leaves before the guest answers.
  let first = dial(kit, "CONNECT 52\n")?
  var lines = session.play(running, [session.Await("asked")])?
  unix.close_fd(first)
  lines += session.play(running, [session.Sleep(100), session.Type("x"), session.Sleep(100)])?
  let second = dial(kit, "CONNECT 53\n")?
  lines += [accepted(second)?]
  lines += session.play(running, [session.Await("open"), session.Interrupt("KILL"), session.Finish(3000)])?
  lines += [take(second, 1)?, guest.report(session.console(running)?)]
  session.close(running)
  unix.close_fd(second)
  Ok(lines.join("\n"))
}

proc policy(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [virtio.get(0, 0), probe.info()])
  var lines = [guest.finish(guest.start(kit, guest.Machine())?)?, f"socket without a device {(kit.dir / "v.sock").exists()?}"]
  # Another program's socket and file next to the declared path.
  let other = unix.listen_stream(kit.dir / "other")?
  defer unix.close_fd(other)?
  let running = begin(kit, [@socket.send(1, socket.Packet(kind: socket.REQUEST))?, @socket.received(1), probe.serial_read()])?
  let mode = (kit.dir / "v.sock").metadata()?
  lines += [f"socket kind {mode.kind}"]
  lines += [if answer(other)? == null { "other socket untouched" } else { "other socket reached" }]
  lines += [guest.perform(running, [session.Type("x")])?]
  guest.prepare(kit, [probe.say("ran")])
  (kit.dir / "v.sock").remove(missing_ok: true)
  (kit.dir / "v.sock").write("mine")
  lines += [f"existing file: {guest.refusal(guest.start(kit, guest.Machine(vsock: true))?)?}", f"file kept {(kit.dir / "v.sock").read_text()? == "mine"}"]
  Ok(lines.join("\n"))
}

proc disconnect(kit: guest.Kit) -> Result[Str] {
  let listener = unix.listen_stream(kit.dir / "v.sock_5000")?
  defer unix.close_fd(listener)?
  guest.prepare(kit, [
    @socket.start()?, @socket.send(1, socket.Packet(kind: socket.REQUEST))?, @socket.received(1), probe.say("open"), probe.serial_read(),
    virtio.done(2, 1), probe.read(socket.NEWS), @socket.heed(2)?, @socket.quiet(1), @socket.send(2, socket.Packet(kind: socket.DATA, data: b"late"))?, @socket.received(2),
    @socket.send(3, socket.Packet(kind: socket.REQUEST, port: 1001))?, @socket.received(3), virtio.get(0, 256),
  ])
  let running = guest.serve(kit)?
  var lines = session.play(running, [@guest.configure(guest.Machine(vsock: true))?, session.start(), session.Await("open")])?
  guard let first = answer(listener)? else { fail "no first connection" }
  lines += session.play(running, [guest.suspend(), guest.snapshot()])?
  session.close(running)
  lines += [take(first, 1)?]
  unix.close_fd(first)
  let restored = guest.serve(kit)?
  lines += session.play(restored, [guest.restore(), guest.proceed(), session.Type("x")])?
  let again = if let second = answer(listener)? { unix.close_fd(second)?; "connected again" } else { "no second connection" }
  Ok([@lines, again, guest.finish(restored)?].join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "host" => host(kit)
    "guest" => client(kit)
    "bidirectional" => bidirectional(kit)
    "eof" => eof(kit)
    "reset" => reset(kit)
    "cid" => cid(kit)
    "backpressure" => backpressure(kit)
    "cancel" => cancel(kit)
    "policy" => policy(kit)
    "snapshot-disconnect" => disconnect(kit)
    else => fail f"no case VSOCK/{name}"
  }
}
