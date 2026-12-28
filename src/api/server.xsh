##! The API socket: a listener and its connections. Requests leave in the order
##! they arrived, and an answer goes to the connection its request came from.

use api.http
use contracts.device
use contracts.errors

const MAX_CONNECTIONS = 10

## A client. outgoing is the answer bytes not sent yet.
export type Connection = {
  fd: Int,
  parser: http.Parser,
  outgoing: Bytes = b"",
  remaining: Int = 0,
  failure: http.Response? = null,
  close_after: Bool = false,
}

## The open socket. limit is the largest request body, spare keeps one
## descriptor to turn away clients when no descriptor is left.
export type Server = {
  path: Path,
  listener: Int,
  limit: Int,
  connections: List[Connection] = [],
  spare: Int,
}

## A request and the descriptor that waits for its answer.
export type Pending = {fd: Int, request: http.Request}

## The server after a descriptor became ready.
export type Polled = {server: Server, requests: List[Pending]}

type Delivery = {connection: Connection, alive: Bool}

proc drop(server: Server, fd: Int) -> Server {
  let _ = unix.close_fd(fd)
  {...server, connections: [connection for connection in server.connections if connection.fd != fd]}
}

proc update_connection(server: Server, connection: Connection) -> Server {
  {...server, connections: [
    if item.fd == connection.fd { connection } else { item } for item in server.connections
  ]}
}

# Linux and macOS: EMFILE is 24 (0x18), ENFILE 23 (0x17), and EAGAIN is 11
# (0xb) or 35 (0x23).
proc flush(connection: Connection) -> Delivery {
  var left = connection.outgoing
  var alive = true
  while left.len() > 0 {
    match unix.write_fd(connection.fd, left) {
      Ok(0) => {
        alive = false
        break
      }
      Ok(written) => { left = left[written..] }
      Err(problem) => {
        if problem.errno != 11 and problem.errno != 35 { alive = false }
        break
      }
    }
  }
  Delivery(connection: {...connection, outgoing: left}, alive: alive)
}

proc enqueue(connection: Connection, response: http.Response) -> Result[Connection, Error] {
  let encoded = http.encode(response)?
  Ok({...connection, outgoing: bytes.concat([connection.outgoing, encoded])})
}

proc settle(server: Server, connection: Connection) -> Result[Server, Error] {
  let flushed = flush(connection)
  if !flushed.alive { return Ok(drop(server, connection.fd)) }
  if flushed.connection.close_after and flushed.connection.outgoing.is_empty() {
    return Ok(drop(server, connection.fd))
  }
  Ok(update_connection(server, flushed.connection))
}

## Listens on a new socket file only its owner can open.
export proc open(path: Path, limit: Int) -> Result[Server, Error] {
  # The runtime allocates its signal wakeup pipe on the first poll.
  let _ = unix.poll_fds([], timeout: 0ms)?
  let listener = unix.listen_stream(path)?
  let spare = match unix.duplicate_fd(listener) {
    Ok(fd) => fd
    Err(problem) => {
      let _ = unix.close_fd(listener)
      let _ = path.remove()
      return Err(problem)
    }
  }
  Ok(Server(path: path, listener: listener, limit: limit, spare: spare))
}

## The descriptors to wait for.
export pure interests(server: Server) -> List[device.Interest] {
  var entries: List[device.Interest] = []
  if server.connections.len() < MAX_CONNECTIONS {
    entries += [device.Interest(fd: server.listener, events: ["readable"])]
  }
  for connection in server.connections {
    let events = if connection.outgoing.is_empty() { ["readable"] } else { ["writable"] }
    entries += [device.Interest(fd: connection.fd, events: events)]
  }
  entries
}

## Accepts a client or reads from one. A client for whom no descriptor is left is
## turned away, and the server goes on.
export proc ready(server: Server, fd: Int) -> Result[Polled, Error] {
  if fd == server.listener {
    var current = server
    while current.connections.len() < MAX_CONNECTIONS {
      match unix.accept_stream(server.listener, 0ms) {
        Ok(client) => {
          current = {
            ...current,
            connections: [@current.connections, Connection(fd: client, parser: http.Parser(limit: server.limit))],
          }
        }
        Err(problem) => {
          if problem.errno == 23 or problem.errno == 24 {
            unix.close_fd(current.spare)
            let refused = unix.accept_stream(server.listener, 0ms)
            if let Ok(client) = refused { let _ = unix.close_fd(client) }
            current = {...current, spare: unix.duplicate_fd(server.listener)?}
            if let Err(problem) = refused { return Err(problem) }
          }
          break
        }
      }
    }
    return Ok(Polled(server: current, requests: []))
  }
  var found: Connection? = null
  for connection in server.connections {
    if connection.fd == fd { found = connection }
  }
  guard let connection = found else { return Ok(Polled(server: server, requests: [])) }
  if !connection.outgoing.is_empty() {
    return Ok(Polled(server: settle(server, connection)?, requests: []))
  }
  let data = match unix.read_fd(fd, 65536) {
    Ok(part) => part
    Err(problem) => {
      if problem.errno == 11 or problem.errno == 35 {
        return Ok(Polled(server: server, requests: []))
      }
      return Ok(Polled(server: drop(server, fd), requests: []))
    }
  }
  if data.is_empty() { return Ok(Polled(server: drop(server, fd), requests: [])) }
  let parsed = http.feed(connection.parser, data)?
  var current = {...connection, parser: parsed.parser}
  if let failure = parsed.failure {
    if parsed.requests.is_empty() {
      current = enqueue(current, failure)?
      current = {...current, close_after: true}
      return Ok(Polled(server: settle(server, current)?, requests: []))
    }
    current = {...current, remaining: parsed.requests.len(), failure: failure}
  }
  let updated = update_connection(server, current)
  var requests: List[Pending] = []
  for request in parsed.requests { requests += [Pending(fd: fd, request: request)] }
  Ok(Polled(server: updated, requests: requests))
}

## Sends an answer. Terminal output gets one bounded drain before shutdown.
export proc answer(server: Server, fd: Int, response: http.Response, terminal = false) -> Result[Server, Error] {
  var found: Connection? = null
  for connection in server.connections {
    if connection.fd == fd { found = connection }
  }
  guard let connection = found else { return Ok(server) }
  var current = enqueue(connection, response)?
  if terminal {
    let deadline = time.monotonic()? + 250000000
    while true {
      let sent = flush(current)
      current = sent.connection
      if !sent.alive or current.outgoing.is_empty() { break }
      let left = deadline - time.monotonic()?
      if left <= 0 { break }
      if unix.poll_fds([{fd, events: ["writable"]}], timeout: time.millis((left + 999999) / 1000000))?.is_empty() { break }
    }
    return Ok(drop(server, fd))
  }
  if let failure = current.failure {
    if current.remaining <= 1 {
      current = enqueue(current, failure)?
      current = {...current, remaining: 0, failure: null, close_after: true}
    } else {
      current = {...current, remaining: current.remaining - 1}
    }
  }
  settle(server, current)
}

## Closes every connection and removes the socket file.
export proc close(server: Server) -> Result[Unit, Error] {
  for connection in server.connections { let _ = unix.close_fd(connection.fd) }
  let _ = unix.close_fd(server.listener)
  let _ = unix.close_fd(server.spare)
  let _ = server.path.remove()
  Ok(())
}
