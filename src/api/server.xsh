##! The API socket: a listener and its connections. Requests leave in the order
##! they arrived, and an answer goes to the connection its request came from.

use api.http
use contracts.device
use contracts.errors

## A client.
export type Connection = {fd: Int, parser: http.Parser}

## The open socket. limit is the largest request body.
export type Server = {path: Path, listener: Int, limit: Int, connections: List[Connection] = []}

## A request and the descriptor that waits for its answer.
export type Pending = {fd: Int, request: http.Request}

## The server after a descriptor became ready.
export type Polled = {server: Server, requests: List[Pending]}

## Listens on a new socket file only its owner can open.
export proc open(path: Path, limit: Int) -> Result[Server, Error] {
  Ok(Server(path:, limit:, listener: unix.listen_stream(path)?))
}

## The descriptors to wait for.
export pure interests(server: Server) -> List[device.Interest] {
  [{fd: server.listener, events: ["readable"]}, @[{fd: connection.fd, events: ["readable"]} for connection in server.connections]]
}

## Accepts a client or reads from one. A client for whom no descriptor is left is
## turned away, and the server goes on.
export proc ready(_server: Server, _fd: Int) -> Result[Polled, Error] {
  Err(errors.VmmError.Unsupported("the HTTP API"))
}

## Sends an answer. A terminal answer drains pending output for a bounded time
## before the caller exits. A client that left is closed and does no harm.
export proc answer(_server: Server, _fd: Int, _response: http.Response, _terminal = false) -> Result[Server, Error] {
  Err(errors.VmmError.Unsupported("the HTTP API"))
}

## Closes every connection and removes the socket file.
export proc close(server: Server) -> Result[Unit, Error] {
  for connection in server.connections { unix.close_fd(connection.fd) }
  unix.close_fd(server.listener)
  server.path.remove()
}
