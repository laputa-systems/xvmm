##! The flattened device tree (DTB) an AArch64 Linux guest reads at boot
##! (Devicetree Specification v0.4, chapter 5). A tree is its list of nodes as
##! they appear in the structure block: Open a node, its Field properties, and
##! Close it.

use contracts.errors

const MAGIC = 3490578157
const VERSION = 17
const LAST_COMPAT = 16
const HEADER = 40
const BEGIN_NODE = 1
const END_NODE = 2
const PROP = 3
const END = 9
const MAX_TOTAL = 1048576

## One property of a node: its name and its value bytes.
export type Property = {name: Str, value: Bytes}
## One entry of a tree: Open starts a node, Field is a property of the open node,
## Close ends it. The first Open is the root, whose name is empty.
export enum Item { Open(Str), Field(Property), Close }

## A reserved memory region the guest must not use.
export type Reservation = {address: Int, size: Int}

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"device tree: {reason}") }

## A big-endian 32-bit cell.
export pure cell(value: Int) -> Result[Bytes, Error] {
  return Err(invalid(f"cell {value} out of range")) if value < 0 or value > 4294967295
  bytes.pack_be(value, 4)
}

## A list of big-endian 32-bit cells.
export pure cells(values: List[Int]) -> Result[Bytes, Error] {
  var out = b""
  for value in values { out = bytes.concat([out, cell(value)?]) }
  Ok(out)
}

## A property that holds one NUL-terminated string.
export pure text(value: Str) -> Result[Bytes, Error] { Ok(bytes.concat([bytes.from_text(value), bytes.zero(1)?])) }

## A property that holds a list of NUL-terminated strings.
export pure texts(values: List[Str]) -> Result[Bytes, Error] {
  var out = b""
  for value in values { out = bytes.concat([out, bytes.from_text(value), bytes.zero(1)?]) }
  Ok(out)
}

## A property that holds a list of big-endian 64-bit numbers, such as reg entries.
export pure quads(values: List[Int]) -> Result[Bytes, Error] {
  var out = b""
  for value in values {
    return Err(invalid(f"quad {value} out of range")) if value < 0
    out = bytes.concat([out, bytes.pack_be(value, 8)?])
  }
  Ok(out)
}

# A property value padded to a four-byte boundary with zeros.
pure pad4(value: Bytes) -> Result[Bytes, Error] {
  let rest = value.len() % 4
  if rest == 0 { return Ok(value) }
  Ok(bytes.concat([value, bytes.zero(4 - rest)?]))
}

# Every property name in the order the encoder meets it, each once.
pure names_of(items: List[Item]) -> Result[List[Str], Error] {
  var names: List[Str] = []
  for item in items {
    if let Field(property) = item {
      if property.name not in names { names += [property.name] }
    }
  }
  return Err(invalid("too many property names")) if names.len() > 65535
  Ok(names)
}

pure offsets(names: List[Str]) -> Map[Int] {
  var table: Map[Int] = {}
  var at = 0
  for name in names {
    table[name] = at
    at += name.byte_len() + 1
  }
  table
}

# The structure block: the items as tokens, then END. depth must end at zero.
pure structure(items: List[Item], places: Map[Int], depth: Int) -> Result[Bytes, Error] {
  var out = b""
  var level = depth
  for item in items {
    match item {
      Open(name) => {
        out = bytes.concat([out, bytes.pack_be(BEGIN_NODE, 4)?, pad4(bytes.concat([bytes.from_text(name), bytes.zero(1)?]))?])
        level += 1
      }
      Field(property) => {
        return Err(invalid(f"property {property.name} is outside a node")) if level == 0
        let offset = places[property.name]
        out = bytes.concat([out, bytes.pack_be(PROP, 4)?, bytes.pack_be(property.value.len(), 4)?, bytes.pack_be(offset, 4)?, pad4(property.value)?])
      }
      Close => {
        return Err(invalid("a node closes that was never opened")) if level == 0
        out = bytes.concat([out, bytes.pack_be(END_NODE, 4)?])
        level -= 1
      }
    }
  }
  return Err(invalid(f"{level} nodes are left open")) if level != 0
  Ok(bytes.concat([out, bytes.pack_be(END, 4)?]))
}

## Encodes a device tree: the header, the memory reservations, the structure
## block and the strings block, all big-endian. boot_cpu is the physical id of
## the boot processor; reservations are the memory the guest must not use.
export proc encode(items: List[Item], boot_cpu: Int = 0, reservations: List[Reservation] = []) -> Result[Bytes, Error] {
  return Err(invalid(f"boot cpu {boot_cpu}")) if boot_cpu < 0 or boot_cpu > 4294967295
  return Err(invalid("a tree starts with an opened root node")) if items.is_empty()
  match items[0] {
    Open(_) => {}
    else => { return Err(invalid("a tree starts with an opened root node")) }
  }
  let names = names_of(items)?
  let places = offsets(names)
  var strings = b""
  for name in names { strings = bytes.concat([strings, bytes.from_text(name), bytes.zero(1)?]) }
  let block = structure(items, places, 0)?
  let rsvmap_at = HEADER
  var map = b""
  for reservation in reservations {
    return Err(invalid("reservation out of range")) if reservation.address < 0 or reservation.size < 0
    map = bytes.concat([map, bytes.pack_be(reservation.address, 8)?, bytes.pack_be(reservation.size, 8)?])
  }
  map = bytes.concat([map, bytes.zero(16)?])
  let struct_at = rsvmap_at + map.len()
  let strings_at = struct_at + block.len()
  let total = strings_at + strings.len()
  return Err(invalid(f"tree of {total} bytes is too large")) if total > MAX_TOTAL
  let header = bytes.concat([
    bytes.pack_be(MAGIC, 4)?, bytes.pack_be(total, 4)?, bytes.pack_be(struct_at, 4)?, bytes.pack_be(strings_at, 4)?,
    bytes.pack_be(rsvmap_at, 4)?, bytes.pack_be(VERSION, 4)?, bytes.pack_be(LAST_COMPAT, 4)?, bytes.pack_be(boot_cpu, 4)?,
    bytes.pack_be(strings.len(), 4)?, bytes.pack_be(block.len(), 4)?,
  ])
  Ok(bytes.concat([header, map, block, strings]))
}
