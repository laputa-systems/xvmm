##! A virtio block device over a host file or block device.
##!
##! A request is a 16-byte header, any number of data buffers and one status
##! byte the device writes. A chain that is no request is finished with length 0
##! and nothing is written to it.

use contracts.device
use contracts.errors
use contracts.machine
use host.files
use memory.guest
use virtio.queue.ring

## The virtio device type.
export const TYPE = 2
## How many queues the driver finds.
export const QUEUES = 1

## Only named backings can be reopened by a legacy snapshot.
export enum Backing { Named, Anonymous }

## An open drive.
export type Block = {drive: machine.Drive, file: FsFile, backing: Backing, sectors: Int, config: Bytes = b"", identity: Bytes = b""}

## The device after serving its queues, and the queues whose driver wants an interrupt.
export type Served = {device: Block, queues: List[ring.Queue], interrupts: List[Int]}

## Opens the host side of the device with host.files. Nothing the guest does can
## open more. host.files decides what is a regular file; a path that resolved to
## a host block device is reported as unsupported instead of malformed.
export proc open(configuration: machine.Drive) -> Result[Block, Error] {
  let file = match files.open(configuration.path, writable: !configuration.read_only) {
    Ok(opened) => opened
    Err(problem) => {
      if let Ok(place) = configuration.path.resolve() {
        if let Ok(kind) = place.kind() {
          if kind == "block" { return Err(errors.VmmError.Unsupported("block devices")) }
        }
      }
      return Err(problem)
    }
  }
  match initialize(configuration, file, Named) {
    Ok(device) => Ok(device)
    Err(error) => {
      if let Err(cleanup) = file.close() {
        return Err(errors.VmmError.Host(errors.combined(error, [cleanup])), cause: error)
      }
      Err(error)
    }
  }
}

const MAX_DISCARD_SECTORS = 262144
const ZEROS = ["", "0", "00", "000", "0000", "00000", "000000", "0000000", "00000000", "000000000"]

# A decimal chunk of a 64-bit unsigned number padded to nine digits.
pure digits9(value: Int) -> Str {
  let text = f"{value}"
  f"{ZEROS[9 - text.byte_len()]}{text}"
}

# The unsigned decimal form of an integer the runtime reports as signed 64-bit.
pure unsigned_text(value: Int) -> Str {
  return f"{value}" if value >= 0
  let half = value - (-9223372036854775807) + 1
  let low = half % 1000000000 + 854775808
  let middle = half / 1000000000 % 1000000000 + 223372036 + low / 1000000000
  let high = half / 1000000000000000000 + 9 + middle / 1000000000
  let rest = middle % 1000000000
  if high > 0 { f"{high}{digits9(rest)}{digits9(low % 1000000000)}" } else if rest > 0 { f"{rest}{digits9(low % 1000000000)}" } else { f"{low % 1000000000}" }
}

## Takes ownership of an authorized backing on success, including anonymous restore copies.
export proc initialize(drive: machine.Drive, file: FsFile, backing: Backing) -> Result[Block, Error] {
  let sectors = file.size()? / 512
  # Firecracker's config space defaults for a regular file: 48 bytes, blk_size
  # 512, topology opt_io_size 128, wce 0, one queue and the discard limits.
  let config = bytes.concat([
    bytes.pack_le(sectors, 8)?, bytes.zero(12)?, bytes.pack_le(512, 4)?, bytes.pack_le(0, 4)?, bytes.pack_le(128, 4)?,
    bytes.pack_le(0, 1)?, bytes.pack_le(0, 1)?, bytes.pack_le(1, 2)?,
    bytes.pack_le(MAX_DISCARD_SECTORS, 4)?, bytes.pack_le(1, 4)?, bytes.pack_le(1, 4)?,
  ])
  # The device id is the opened file's st_dev, st_rdev (0 for a regular file)
  # and st_ino in decimal, truncated or zero padded to 20 bytes.
  let identity = file.identity()?
  let name = bytes.from_text(f"{unsigned_text(identity.dev)}0{unsigned_text(identity.ino)}")
  let length = if name.len() < 20 { name.len() } else { 20 }
  let disk_id = bytes.concat([name[..length], bytes.zero(20 - length)?])
  Ok(Block(drive:, file:, backing:, sectors:, config:, identity: disk_id))
}

## The feature bits the device offers, without VIRTIO_F_VERSION_1.
export pure features(device: Block) -> Int {
  536876096 + (if device.drive.read_only { 32 } else { 0 }) + (if device.drive.writeback { 512 } else { 0 })
}

## The device configuration space.
export pure configuration(device: Block) -> Bytes { device.config }

proc request(device: Block, ram: guest.Memory, chain: ring.Chain) -> Result[Int, Error] {
  if !chain.terminated { return Ok(0) }
  let buffers = chain.buffers
  if buffers.len() < 2 { return Ok(0) }
  let first = buffers[0]
  let last = buffers[buffers.len() - 1]
  if first.writable or first.length < 16 or !last.writable or last.length < 1 { return Ok(0) }
  if guest.locate(ram.ranges, last.address, 1) is Err(_) { return Ok(0) }
  let header = guest.read(ram, first.address, 16)
  guard let raw = header else { return Ok(0) }
  let kind = bytes.unpack_le(raw, 4)?
  let sector = bytes.unpack_signed(raw, 8, 8, "little")?
  let data = buffers[1..buffers.len() - 1]
  if kind != 4 and data.is_empty() { return Ok(0) }
  var length = 0
  for buffer in data {
    if (kind == 0 or kind == 8) and !buffer.writable { return Ok(0) }
    if kind == 1 and buffer.writable { return Ok(0) }
    length += buffer.length
  }
  if kind == 0 or kind == 1 {
    if length % 512 != 0 or sector < 0 or sector > device.sectors or length / 512 > device.sectors - sector { return Ok(0) }
    if length > 4294967294 { return Ok(0) }
  }
  if kind == 8 and length < 20 { return Ok(0) }
  var status = 0
  var written = 0
  if kind == 0 or kind == 1 {
    for buffer in data {
      if guest.locate(ram.ranges, buffer.address, buffer.length) is Err(_) { status = 1 }
    }
    if kind == 1 and device.drive.read_only { status = 1 }
    var position = sector * 512
    if status == 0 {
      for buffer in data {
        var at = 0
        while at < buffer.length and status == 0 {
          let remaining = buffer.length - at
          let count = if remaining < 65536 { remaining } else { 65536 }
          if kind == 0 {
            match device.file.read_at(position, count) {
              Ok(chunk) => if chunk.len() == count {
                guest.write(ram, buffer.address + at, chunk)?
                written += count
              } else { status = 1 }
              Err(_) => { status = 1 }
            }
          } else {
            let chunk = guest.read(ram, buffer.address + at, count)?
            if device.file.write_at(position, chunk) is Err(_) { status = 1 }
          }
          at += count
          position += count
        }
      }
    }
  } else if kind == 4 {
    if device.file.sync() is Err(_) { status = 1 }
  } else if kind == 8 {
    let destination = ring.Chain(head: chain.head, buffers: data, terminated: true)
    if ring.write(destination, ram, 0, device.identity) is Err(_) {
      status = 1
    } else {
      written = 20
      if length != 20 { status = 1 }
    }
  } else {
    status = 2
  }
  guest.write(ram, last.address, bytes.pack_le(status, 1)?)?
  Ok(written + 1)
}

## Serves the requests of a queue the driver notified. The guest cannot make
## this fail: a request it got wrong is answered or left in the queue.
export proc notify(device: Block, queues: List[ring.Queue], ram: guest.Memory, index: Int) -> Result[Served, Error] {
  if index < 0 or index >= queues.len() { return Ok(Served(device:, queues:, interrupts: [])) }
  var queue = queues[index]
  if !queue.ready { return Ok(Served(device:, queues:, interrupts: [])) }
  var count = 0
  while count < queue.size {
    let taken = ring.take(queue, ram)
    guard let next = taken else { queue = {...queue, ready: false}; break }
    queue = next.queue
    guard let chain = next.chain else { break }
    let length = request(device, ram, chain)?
    let finished = ring.finish(queue, ram, chain, length)
    guard let done = finished else { queue = {...queue, ready: false}; break }
    queue = done
    count += 1
  }
  let settled = ring.settle(queue, ram)
  var interrupts: List[Int] = []
  if let Ok(done) = settled {
    queue = done.queue
    if done.interrupt { interrupts = [index] }
  } else { queue = {...queue, ready: false} }
  Ok(Served(device:, queues: [if i == index { queue } else { queues[i] } for i in range(queues.len())], interrupts:))
}

## The host descriptors that can give the device work now.
export pure interests(_device: Block, _queues: List[ring.Queue]) -> List[device.Interest] { [] }

## Serves a host descriptor of interests that became ready.
export proc ready(_device: Block, _queues: List[ring.Queue], _ram: guest.Memory, _fd: Int, _events: List[Str]) -> Result[Served, Error] {
  Err(errors.VmmError.Unsupported("block devices"))
}

## Ends every transfer and returns the device as opened.
export proc reset(device: Block) -> Result[Block, Error] { Ok(device) }

## Releases every host resource. Closing performs no backend I/O: the frozen
## short-io control kills the process on fsync or fdatasync after a truncated
## request, so a Writeback drive reaches durability through FLUSH or sync.
export proc close(device: Block) -> Result[Unit, Error] {
  device.file.close()
}
