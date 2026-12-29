##! Versioned device payloads contain guest state only. Host handles come from freshly opened models.

use contracts.errors
use devices.block.block
use devices.net.nic
use devices.vsock.vsock
use lifecycle.devices
use memory.guest
use snapshot.store.memory
use virtio.queue.ring

## Block image length, digest, configuration and guest-visible identity.
export const BLOCK = "block-v1"
## Network state including queued frames and descriptor chains.
export const NET = "net-v1"
## Port allocator and transport reset handshake of the disconnected socket device.
export const VSOCK = "vsock-v2"

type Network = {
  received: Str, accepted: Int?, pending_tx: Str, pending_chain: ring.Chain?,
  tx_stopped: Bool, rx_stopped: Bool, rx_chains: List[ring.Chain],
}

## Stable discriminator for an opened model.
export pure kind(model: devices.Model) -> Str {
  match model {
    devices.Block(_) => BLOCK
    devices.Net(_) => NET
    devices.Vsock(_) => VSOCK
  }
}

proc backing(device: block.Block, size: Int) -> Result[Bytes, Error] {
  if size / 512 != device.sectors { return Err(errors.VmmError.Invalid("changed disk geometry")) }
  let digest = memory.digest(device.file, size)?
  Ok(bytes.concat([bytes.pack_le(size, 8)?, digest.base64().base64_decode()?, device.config]))
}

## Flushes backing files before binding the saved identity to their contents.
export proc encode(model: devices.Model) -> Result[Bytes, Error] {
  match model {
    devices.Block(device) => {
      device.file.sync()?
      Ok(bytes.concat([backing(device, device.file.size()?)?, device.identity]))
    }
    devices.Net(device) => Ok(bytes.from_text(json.encode(Network(
      received: device.received.base64(), accepted: device.accepted, pending_tx: device.pending_tx.base64(),
      pending_chain: device.pending_chain, tx_stopped: device.tx_stopped, rx_stopped: device.rx_stopped, rx_chains: device.rx_chains,
    ))?))
    devices.Vsock(device) => Ok(bytes.concat([bytes.pack_le(device.next_port, 4)?,
      bytes.from_ints([if device.reset_event { 1 } else { 0 }, if device.event_ack { 1 } else { 0 }])?]))
  }
}

pure valid(chain: ring.Chain, size: Int, ranges: List[guest.Range], writable: Bool) -> Bool {
  if !chain.terminated or chain.head < 0 or chain.head >= size or chain.buffers.is_empty() or chain.buffers.len() > size { return false }
  var total = 0
  for buffer in chain.buffers {
    let length = if buffer.length == 0 { 1 } else { buffer.length }
    if buffer.writable != writable or buffer.length > 4294967295 - total or guest.locate(ranges, buffer.address, length) is Err(_) { return false }
    total += buffer.length
  }
  total > 0
}

proc network(device: nic.Nic, data: Bytes, queues: List[ring.Queue], ranges: List[guest.Range], accepted: Int, activated: Bool) -> Result[devices.Model, Error] {
  let invalid = errors.VmmError.Invalid("network snapshot")
  if data.len() > 262144 { return Err(invalid) }
  guard let text = data.utf8() else { return Err(invalid) }
  guard let raw = json.decode(text) else { return Err(invalid) }
  guard let saved = raw.require_exact(Network) else { return Err(invalid) }
  if json.encode(saved)? != text { return Err(invalid) }
  guard let received = saved.received.base64_decode() else { return Err(invalid) }
  guard let pending_tx = saved.pending_tx.base64_decode() else { return Err(invalid) }
  if (!received.is_empty() and received.len() < 12) or (!pending_tx.is_empty() and pending_tx.len() < 12) { return Err(invalid) }
  if received.len() > 65562 or pending_tx.len() > 65562 or saved.rx_chains.len() > queues[0].size { return Err(invalid) }
  if pending_tx.is_empty() != (saved.pending_chain == null) { return Err(invalid) }
  if let chain = saved.pending_chain {
    if !queues[1].ready or !valid(chain, queues[1].size, ranges, false) { return Err(invalid) }
    if (chain.buffers |> map .length |> sum()) != pending_tx.len() { return Err(invalid) }
  }
  if (saved.accepted != null) != activated { return Err(invalid) }
  if saved.tx_stopped and saved.pending_chain != null { return Err(invalid) }
  if (saved.rx_stopped and !queues[0].ready) or (saved.tx_stopped and !queues[1].ready) { return Err(invalid) }
  if !balanced(queues[0], saved.rx_chains.len()) or !balanced(queues[1], if saved.pending_chain == null { 0 } else { 1 }) { return Err(invalid) }
  let minimum = if accepted.bit_and(32768) != 0 { 12 } else if accepted.bit_and(1408) != 0 { 65562 } else { 1526 }
  var capacity = 0
  var descriptors = 0
  for chain in saved.rx_chains {
    descriptors += chain.buffers.len()
    if descriptors > queues[0].size { return Err(invalid) }
    if !queues[0].ready or !valid(chain, queues[0].size, ranges, true) { return Err(invalid) }
    let length = chain.buffers |> map .length |> sum()
    if length < minimum or length > 4294967295 - capacity { return Err(invalid) }
    capacity += length
  }
  var restored = device
  if let features = saved.accepted {
    if features != accepted { return Err(invalid) }
    restored = nic.activate(device, features)?
  } else if saved.rx_stopped or saved.tx_stopped or !received.is_empty() or !pending_tx.is_empty() or !saved.rx_chains.is_empty() { return Err(invalid) }
  Ok(devices.Net({...restored, received, pending_tx, pending_chain: saved.pending_chain, tx_stopped: saved.tx_stopped,
    rx_stopped: saved.rx_stopped, rx_chains: saved.rx_chains}))
}

pure balanced(queue: ring.Queue, retained: Int) -> Bool {
  queue.settled == queue.next_used and queue.next_available == (queue.next_used + retained) % 65536
}

## An unacknowledged reset must still have a published event in the used ring.
export proc require_event(queue: ring.Queue, ram: guest.Memory, activated: Bool) -> Result[Unit, Error] {
  let invalid = errors.VmmError.Invalid("unpublished vsock reset")
  if !activated or !queue.ready or !balanced(queue, 0) or ring.validate(queue, ram.ranges) is Err(_) { return Err(invalid) }
  let used = guest.read(ram, queue.device, 4 + queue.size * 8)?
  let at = 4 + 8 * ((queue.next_used + 65535) % queue.size)
  if bytes.unpack_le(used, 2, offset: 2)? != queue.next_used or bytes.unpack_le(used, 4, offset: at)? >= queue.size or
    bytes.unpack_le(used, 4, offset: at + 4)? < 4 { return Err(invalid) }
  Ok(())
}

## Restores the saved model on fresh handles. Existing vsock streams cannot migrate.
export proc restore(model: devices.Model, data: Bytes, queues: List[ring.Queue], ranges: List[guest.Range], accepted: Int, activated: Bool) -> Result[devices.Model, Error] {
  match model {
    devices.Block(device) => {
      if !balanced(queues[0], 0) { return Err(errors.VmmError.Invalid("unfinished block request")) }
      let size = device.file.size()?
      if data.len() != 40 + device.config.len() + 20 or data[..8] != bytes.pack_le(size, 8)? or
        data[..data.len() - 20] != backing(device, size)? {
        return Err(errors.VmmError.Invalid("snapshot disk identity"))
      }
      let identity = data[data.len() - 20..]
      var padding = false
      for index in range(20) {
        let digit = bytes.unpack_le(identity, 1, offset: index)?
        if digit == 0 and index >= 3 { padding = true; continue }
        if padding or digit < 48 or digit > 57 { return Err(errors.VmmError.Invalid("block identity")) }
      }
      Ok(devices.Block({...device, identity}))
    }
    devices.Net(device) => network(device, data, queues, ranges, accepted, activated)
    devices.Vsock(device) => {
      if data.len() != 6 { return Err(errors.VmmError.Invalid("vsock snapshot")) }
      let reset = bytes.unpack_le(data, 1, offset: 4)?
      let ack = bytes.unpack_le(data, 1, offset: 5)?
      if reset + ack > 1 or (!activated and reset + ack != 0) or (ack == 1 and !queues[2].ready) { return Err(errors.VmmError.Invalid("vsock reset state")) }
      for queue in queues {
        if !balanced(queue, 0) { return Err(errors.VmmError.Invalid("unfinished vsock request")) }
      }
      let socket = {...device, next_port: bytes.unpack_le(data, 4)?, reset_event: reset == 1, event_ack: ack == 1}
      Ok(devices.Vsock(if !activated or socket.event_ack or socket.reset_event { socket } else { vsock.transport_reset(socket) }))
    }
  }
}
