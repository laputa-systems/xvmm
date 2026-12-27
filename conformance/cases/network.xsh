##! The network device on a TAP interface.

use guest
use packet
use probe
use session
use virtio

const GRANT = {kvm: true, network: true}

proc begin(kit: guest.Kit, operations: List[probe.Op], machine: guest.Machine = packet.machine()) -> Result[session.Session] {
  guest.prepare(kit, operations)
  guest.start(kit, machine, allowance: GRANT)
}

proc conclude(running: session.Session, steps: List[session.Step]) -> Result[Str] { guest.perform(running, steps) }

proc tunnels(running: session.Session) -> Result[Str] {
  Ok(f"interfaces open {[target for target in session.descriptors(running)? if "net/tun" in target].len()}")
}

proc tap(kit: guest.Kit) -> Result[Str] {
  let out = packet.outgoing(guest.nonce()?)
  let back = packet.incoming(guest.nonce()?)
  let running = begin(kit, [
    virtio.get(0, 0), virtio.get(0, 4), virtio.get(0, 8), virtio.put(0, 20, 0), virtio.get(0, 16), virtio.put(0, 20, 1), virtio.get(0, 16),
    @[virtio.get(0, 256 + index, width: 1) for index in range(6)], probe.info(),
    @packet.start(), @packet.expect(1)?, probe.say("ready"), @packet.send(1, out)?, @packet.received(1, back),
  ])?
  let shown = conclude(running, [session.Await("ready"), session.Capture([out.base64()]), session.Inject([back.base64()])])?
  let refused = collect {
    for name in ["tap0", "tap9", "", "a-name-that-is-too-long"] {
      guest.prepare(kit, [probe.say("ran")])
      yield f"interface {name}: {guest.refusal(guest.start(kit, guest.Machine(tap: name), allowance: GRANT)?)?}"
    }
  }
  Ok([shown, @refused].join("\n"))
}

proc disabled(kit: guest.Kit) -> Result[Str] {
  let shown = collect {
    for machine in [guest.Machine(), packet.machine()] {
      let running = begin(kit, [virtio.get(0, 0), probe.info(), probe.say("ready"), probe.serial_read()], machine:)?
      let _ = session.play(running, [session.Await("ready")])?
      yield tunnels(running)?
      yield conclude(running, [session.Type("x"), session.Capture([])])?
    }
  }
  Ok(shown.join("\n"))
}

proc transmit(kit: guest.Kit) -> Result[Str] {
  let frames = [packet.outgoing(guest.nonce(length:)?) for length in [1, 46, 1000, 1500]]
  let joined = packet.outgoing(guest.nonce(length: 900)?)
  let at = packet.place(24)
  let pieces = [[0, 12], [12, 14], [26, 400], [426, 500]]
  let sends = collect { for index in range(4) { yield @packet.send(index + 1, frames[index])? } }
  let running = begin(kit, [
    @packet.start(), @sends,
    probe.copy(at, bytes.concat([bytes.zero(12)?, joined])),
    # The same frame in pieces that are not next to each other.
    @[probe.copy(at + 65536 * (index + 1), bytes.concat([bytes.zero(12)?, joined])[pieces[index][0]..pieces[index][0] + pieces[index][1]]) for index in range(4)],
    @packet.offer(5, [virtio.Buffer(address: at + 65536 * (index + 1), length: pieces[index][1]) for index in range(4)])?, @packet.sent(5),
    probe.irq_wait(),
  ])?
  conclude(running, [session.Capture([@[frame.base64() for frame in frames], joined.base64()])])
}

proc receive(kit: guest.Kit) -> Result[Str] {
  let frames = [packet.incoming(guest.nonce(length:)?) for length in [1, 46, 1000, 1500]]
  let late = packet.incoming(guest.nonce(length: 100)?)
  let buffers = collect { for index in range(4) { yield @packet.expect(index + 1)? } }
  let arrivals = collect { for index in range(4) { yield @packet.check(index + 1, frames[index]) } }
  let running = begin(kit, [
    @packet.start(), @buffers, probe.say("ready"), packet.arrived(4), @arrivals, probe.irq_wait(),
    probe.say("no buffer"), probe.serial_read(), @packet.expect(5)?, @packet.received(5, late),
  ])?
  conclude(running, [
    session.Await("ready"), session.Inject([frame.base64() for frame in frames]), session.Await("no buffer"), session.Inject([late.base64()]),
    session.Sleep(100), session.Type("x"), session.Capture([]),
  ])
}

proc link(kit: guest.Kit) -> Result[Str] {
  let frames = [packet.outgoing(guest.nonce()?) for _ in range(3)]
  let back = packet.incoming(guest.nonce()?)
  let running = begin(kit, [
    @packet.start(), @packet.send(1, frames[0])?, probe.say("one"), probe.serial_read(), @packet.send(2, frames[1])?, virtio.get(0, 112), probe.say("two"),
    probe.serial_read(), @packet.send(3, frames[2])?, @packet.expect(1)?, probe.say("three"), @packet.received(1, back),
  ])?
  conclude(running, [
    session.Await("one"), session.Capture([frames[0].base64()]), session.Inject(["down"]), session.Sleep(100), session.Type("x"), session.Await("two"),
    session.Inject(["up"]), session.Sleep(100), session.Type("x"), session.Await("three"), session.Inject([back.base64()]),
    session.Capture([frames[0].base64(), frames[2].base64()]),
  ])
}

proc reset(kit: guest.Kit) -> Result[Str] {
  let frames = [packet.outgoing(guest.nonce()?) for _ in range(3)]
  let back = packet.incoming(guest.nonce()?)
  let running = begin(kit, [
    @packet.start(), @packet.send(1, frames[0])?, virtio.put(0, 112, 0), virtio.get(0, 112), probe.write(virtio.used(1) + 2, 0, width: 2),
    @packet.send(2, frames[1])?, @packet.start(), virtio.get(0, 112), @packet.send(1, frames[2])?, @packet.expect(1)?, probe.say("ready"), @packet.received(1, back),
  ])?
  conclude(running, [session.Await("ready"), session.Inject([back.base64()]), session.Capture([frames[0].base64(), frames[2].base64()])])
}

proc malformed(kit: guest.Kit) -> Result[Str] {
  let good = packet.outgoing(guest.nonce()?)
  let back = packet.incoming(guest.nonce()?)
  let at = packet.place(24)
  let chains = [
    [virtio.Buffer(address: at, length: 0)], [virtio.Buffer(address: at, length: 11)], [virtio.Buffer(address: at, length: 12)],
    [virtio.Buffer(address: at, length: 60, writable: true)], [virtio.Buffer(address: at, length: 65563)], [virtio.Buffer(address: -4096, length: 100)],
    [virtio.Buffer(address: 134217728 - 20, length: 100)], [virtio.Buffer(address: at, length: 12), virtio.Buffer(address: 4294967296, length: 100)],
  ]
  let offers = collect {
    for index in range(chains.len()) {
      yield @packet.offer(index + 1, chains[index])?
      yield @packet.sent(index + 1)
    }
  }
  let running = begin(kit, [
    @packet.start(), @offers, probe.say("good"), @packet.send(chains.len() + 1, good)?, @packet.expect(1)?, probe.say("ready"), @packet.received(1, back), virtio.get(0, 112),
  ])?
  conclude(running, [session.Await("ready"), session.Inject([back.base64()]), session.Capture([good.base64()])])
}

proc bounded(kit: guest.Kit) -> Result[Str] {
  let first = packet.incoming(guest.nonce()?)
  let last = packet.outgoing(guest.nonce()?)
  let flood = packet.incoming(bytes.zero(1400)?).base64()
  let running = begin(kit, [
    @packet.start(), probe.say("ready"), probe.serial_read(ms: 20000), @packet.expect(1)?, @packet.received(1, first), @packet.send(1, last)?,
  ])?
  let _ = session.play(running, [session.Await("ready"), session.Inject([first.base64()])])?
  let before = memory(running)?
  for _ in range(50) { let _ = session.play(running, [session.Inject([flood for _ in range(100)])])? }
  let _ = session.play(running, [session.Sleep(300)])?
  let grown = memory(running)? - before
  Ok(f"{conclude(running, [session.Type("x"), session.Capture([last.base64()])])?}\nmemory bounded {grown < 4096}")
}

# The resident memory of the monitor in KiB.
proc memory(running: session.Session) -> Result[Int] {
  let status = fp"/proc/{session.monitor(running)?}/status".read_text()?
  [line.split(":")[1].replace("kB", with: "").trim().parse_int()? for line in status.lines() if line.starts_with("VmRSS")][0]
}

proc egress(kit: guest.Kit) -> Result[Str] {
  let runs = ["one", "two"] |> par-map(jobs: 2) { |name|
    let own = {...kit, dir: kit.dir / name}
    own.dir.mkdir()
    let frame = packet.outgoing(guest.nonce()?)
    let running = begin(own, [@packet.start(), @packet.send(1, frame)?, probe.say("ready"), probe.serial_read(), @packet.expect(1)?, probe.pause(200), probe.read(virtio.used(0) + 2, width: 2)])?
    let _ = session.play(running, [session.Await("ready")])?
    [tunnels(running)?, conclude(running, [session.Sleep(200), session.Type("x"), session.Capture([frame.base64()])])?].join("\n")
  } |> collect
  Ok(runs.join("\n"))
}

proc separate(kit: guest.Kit) -> Result[Str] {
  let request = bytes.from_text(session.encode(session.Request(method: "PATCH", path: "/vm", body: "{\"state\":\"Paused\"}")))
  let frame = packet.outgoing(request)
  guest.prepare(kit, [@packet.start(), @packet.send(1, frame)?, probe.copy(packet.place(30), request), probe.say("ready"), probe.serial_read(), probe.say("still running")])
  let running = guest.serve(kit, allowance: GRANT)?
  guest.perform(running, [
    @guest.configure(packet.machine())?, session.start(), session.Await("ready"), session.get("/"), session.Capture([frame.base64()]), session.Type("x"),
  ])
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "tap" => tap(kit)
    "disabled" => disabled(kit)
    "transmit" => transmit(kit)
    "receive" => receive(kit)
    "link" => link(kit)
    "reset" => reset(kit)
    "malformed" => malformed(kit)
    "bounded" => bounded(kit)
    "egress" => egress(kit)
    "socket-isolation" => separate(kit)
    else => fail f"no case NET/{name}"
  }
}
