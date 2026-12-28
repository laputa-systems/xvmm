##! Versioned device payloads contain guest state only. Host handles come from freshly opened models.

use contracts.errors
use devices.block.block
use devices.net.nic
use devices.vsock.vsock
use lifecycle.devices
use memory.guest
use snapshot.store.memory
use virtio.queue.ring

type Network = {
  received: Str, accepted: Int?, pending_tx: Str, pending_chain: ring.Chain?,
  tx_stopped: Bool, rx_stopped: Bool, rx_chains: List[ring.Chain],
}

## Stable discriminator for an opened model.
export pure kind(model: devices.Model) -> Str {
  match model {
    devices.Block(_) => "block-v1"
    devices.Net(_) => "net-v1"
    devices.Vsock(_) => "vsock-v1"
  }
}

proc backing(device: block.Block) -> Result[Bytes, Error] {
  let size = device.file.size()?
  if size / 512 != device.sectors { return Err(errors.VmmError.Invalid("changed disk geometry")) }
  let digest = memory.digest(device.file, size)?
  Ok(bytes.concat([bytes.pack_le(size, 8)?, digest.base64().base64_decode()?, device.config]))
}

## Flushes backing files before binding the saved identity to their contents.
export proc encode(model: devices.Model) -> Result[Bytes, Error] {
  match model {
    devices.Block(device) => {
      device.file.sync()?
      Ok(bytes.concat([backing(device)?, device.identity]))
    }
    devices.Net(device) => Ok(bytes.from_text(json.encode(Network(
      received: device.received.base64(), accepted: device.accepted, pending_tx: device.pending_tx.base64(),
      pending_chain: device.pending_chain, tx_stopped: device.tx_stopped, rx_stopped: device.rx_stopped, rx_chains: device.rx_chains,
    ))?))
    devices.Vsock(device) => bytes.pack_le(device.next_port, 4)
  }
}

pure valid(chain: ring.Chain, size: Int, ranges: List[guest.Range], writable: Bool) -> Bool {
  if !chain.terminated or chain.head < 0 or chain.head >= size or chain.buffers.is_empty() or chain.buffers.len() > size { return false }
  for buffer in chain.buffers {
    if buffer.writable != writable or buffer.length > 4294967295 or guest.locate(ranges, buffer.address, buffer.length) is Err(_) { return false }
  }
  true
}

proc network(device: nic.Nic, data: Bytes, queues: List[ring.Queue], ranges: List[guest.Range], accepted: Int) -> Result[devices.Model, Error] {
  let invalid = errors.VmmError.Invalid("network snapshot")
  if data.len() > 8388608 { return Err(invalid) }
  let saved = json.decode(data.utf8()?)?.require_exact(Network)?
  let received = saved.received.base64_decode()?
  let pending_tx = saved.pending_tx.base64_decode()?
  if received.len() > 65562 or pending_tx.len() > 65562 or saved.rx_chains.len() > queues[0].size { return Err(invalid) }
  if pending_tx.is_empty() != (saved.pending_chain == null) { return Err(invalid) }
  if let chain = saved.pending_chain {
    if !queues[1].ready or !valid(chain, queues[1].size, ranges, false) { return Err(invalid) }
  }
  for chain in saved.rx_chains {
    if !queues[0].ready or !valid(chain, queues[0].size, ranges, true) { return Err(invalid) }
  }
  var restored = device
  if let features = saved.accepted {
    if features != accepted { return Err(invalid) }
    restored = nic.activate(device, features)?
  } else if !received.is_empty() or !pending_tx.is_empty() or !saved.rx_chains.is_empty() { return Err(invalid) }
  Ok(devices.Net({...restored, received, pending_tx, pending_chain: saved.pending_chain, tx_stopped: saved.tx_stopped,
    rx_stopped: saved.rx_stopped, rx_chains: saved.rx_chains}))
}

## Restores the saved model on fresh handles. Existing vsock streams cannot migrate.
export proc restore(model: devices.Model, data: Bytes, queues: List[ring.Queue], ranges: List[guest.Range], accepted: Int) -> Result[devices.Model, Error] {
  match model {
    devices.Block(device) => {
      if data.len() != 40 + device.config.len() + 20 or data[..data.len() - 20] != backing(device)? {
        return Err(errors.VmmError.Invalid("snapshot disk identity"))
      }
      Ok(devices.Block({...device, identity: data[data.len() - 20..]}))
    }
    devices.Net(device) => network(device, data, queues, ranges, accepted)
    devices.Vsock(device) => {
      if data.len() != 4 { return Err(errors.VmmError.Invalid("vsock snapshot")) }
      let port = bytes.unpack_le(data, 4)?
      if port < 1073741824 { return Err(errors.VmmError.Invalid("vsock port")) }
      Ok(devices.Vsock(vsock.transport_reset({...device, next_port: port})))
    }
  }
}
