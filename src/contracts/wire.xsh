##! Little-endian fields of the structures guests and the kernel share.

use contracts.errors

## Returns data with an integer field of width bytes replaced.
export pure put(data: Bytes, at: Int, value: Int, width: Int) -> Result[Bytes, Error] {
  if let changed = bytes.with_le(data, value, width, offset: at) { return Ok(changed) }
  Err(errors.VmmError.Invalid(f"field at {at} of {data.len()} bytes"))
}

## Returns data with the bytes at an offset replaced by patch.
export pure splice(data: Bytes, at: Int, patch: Bytes) -> Result[Bytes, Error] {
  if let changed = bytes.with_bytes(data, at, patch) { return Ok(changed) }
  Err(errors.VmmError.Invalid(f"field at {at} of {data.len()} bytes"))
}

## The smaller of two numbers.
export pure least(one: Int, other: Int) -> Int { if one < other { one } else { other } }

## The larger of two numbers.
export pure most(one: Int, other: Int) -> Int { if one > other { one } else { other } }

pure digit(text: Bytes) -> Int? {
  let digits = b"0123456789abcdef"
  for index in range(16) { return index when digits[index..index + 1] == text }
  null
}

## The value of two hexadecimal digits.
export pure hex_byte(text: Str) -> Result[Int, Error] {
  let folded = bytes.from_text(text.lower())
  if folded.len() == 2 {
    if let high = digit(folded[0..1]) { if let low = digit(folded[1..2]) { return Ok(high * 16 + low) } }
  }
  Err(errors.VmmError.Invalid(f"hexadecimal byte {text}"))
}
