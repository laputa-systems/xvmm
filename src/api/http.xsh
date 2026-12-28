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

## Continues with the next bytes of a connection.
export pure feed(_parser: Parser, _data: Bytes) -> Result[Parsed, Error] {
  Err(errors.VmmError.Unsupported("the HTTP API"))
}

## The bytes of an answer.
export pure encode(_response: Response) -> Result[Bytes, Error] {
  Err(errors.VmmError.Unsupported("the HTTP API"))
}
