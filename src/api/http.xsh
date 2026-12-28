##! The bounded HTTP/1.1 subset of the API socket. The parser takes bytes in
##! pieces of any size and never touches a socket.

use contracts.errors

## The largest request body, unless the operator sets another.
export const MAX_BODY = 51200

## The longest request line with its headers. No parser holds more.
export const MAX_HEAD = 8192

## A complete request.
export type Request = {method: Str, path: Str, body: Bytes}

## An answer. An empty body sends no content.
export type Response = {status: Int, body: Bytes = b""}

## The bytes of a request that is not complete yet, and the largest body.
export type Parser = {pending: Bytes = b"", limit: Int = MAX_BODY}

## The requests that became complete, in order. failure is the 400 answer to
## malformed or oversized input, after which the connection closes.
export type Parsed = {parser: Parser, requests: List[Request], failure: Response?}

pure failure(requests: List[Request]) -> Parsed {
  Parsed(parser: Parser(), requests: requests, failure: Response(status: 400, body: b"{}"))
}

pure absolute_path(uri: Str) -> Str {
  if uri.starts_with("http://") {
    let rest = uri[7..]
    if rest.is_empty() { return "" }
    let slash = rest.find("/")
    if slash == null { return "" }
    let at = slash ?? 0
    return rest[at..]
  }
  if uri.starts_with("/") { return uri }
  ""
}

pure method_allowed(method: Str) -> Bool {
  method in ["GET", "PUT", "PATCH", "DELETE"]
}

pure version_allowed(version: Str) -> Bool {
  version == "HTTP/1.1" or version == "HTTP/1.0"
}

## Continues with the next bytes of a connection.
export pure feed(parser: Parser, data: Bytes) -> Result[Parsed, Error] {
  let buffer = bytes.concat([parser.pending, data])
  var requests: List[Request] = []
  var at = 0
  while at < buffer.len() {
    let tail = buffer[at..]
    let split = tail.find(b"\r\n\r\n")
    if split == null {
      if tail.len() > MAX_HEAD { return Ok(failure(requests)) }
      return Ok(Parsed(parser: Parser(pending: tail, limit: parser.limit), requests: requests, failure: null))
    }
    let head_end = split ?? 0
    if head_end + 4 > MAX_HEAD { return Ok(failure(requests)) }
    let decoded = tail[..head_end].utf8()
    let text = match decoded {
      Ok(value) => value
      Err(_) => { return Ok(failure(requests)) }
    }
    let lines = text.split("\r\n")
    let fields = lines[0].split(" ")
    if fields.len() != 3 { return Ok(failure(requests)) }
    let method = fields[0]
    let target = fields[1]
    let version = fields[2]
    if !method_allowed(method) { return Ok(failure(requests)) }
    let path = absolute_path(target)
    if path.is_empty() { return Ok(failure(requests)) }
    if !version_allowed(version) { return Ok(failure(requests)) }
    var length: Int? = null
    for index in range(1, lines.len()) {
      let header = lines[index]
      let colon_found = header.find(":")
      if colon_found == null { return Ok(failure(requests)) }
      let colon = colon_found ?? 0
      let key = header[..colon].trim().lower()
      let value = header[colon + 1..].trim()
      if key == "content-length" {
        let digits = if value.starts_with("+") { value[1..] } else { value }
        match digits.parse_int() {
          Ok(number) => {
            if number < 0 { return Ok(failure(requests)) }
            length = number
          }
          Err(_) => { return Ok(failure(requests)) }
        }
      }
    }
    let body_length = length ?? 0
    if body_length > parser.limit { return Ok(failure(requests)) }
    let body_start = head_end + 4
    let available = tail.len() - body_start
    if available < body_length {
      return Ok(Parsed(parser: Parser(pending: tail, limit: parser.limit), requests: requests, failure: null))
    }
    let body = tail[body_start..body_start + body_length]
    requests += [Request(method: method, path: path, body: body)]
    at += body_start + body_length
  }
  Ok(Parsed(parser: Parser(pending: b"", limit: parser.limit), requests: requests, failure: null))
}

## The bytes of an answer.
export pure encode(response: Response) -> Result[Bytes, Error] {
  if response.status < 100 or response.status > 999 {
    return Err(errors.VmmError.Invalid(f"HTTP status {response.status}"))
  }
  let head = f"HTTP/1.1 {response.status} \r\nServer: Firecracker API\r\nConnection: keep-alive\r\n"
  if response.status == 204 or (response.status >= 100 and response.status < 200) {
    return Ok(bytes.from_text(f"{head}\r\n"))
  }
  let body = response.body
  let full = f"{head}Content-Type: application/json\r\nContent-Length: {body.len()}\r\n\r\n"
  Ok(bytes.concat([bytes.from_text(full), body]))
}
