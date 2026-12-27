##! Interrupts, timers and the serial console.

use guest
use probe
use session

const SERIAL_LINE = 4
const TRANSMIT = 2
const RECEIVE = 1

pure register(index: Int) -> Int { probe.COM1 + index }

proc typed(kit: guest.Kit) -> Result[Str] {
  let secret = guest.nonce(12)?.hex()
  guest.prepare(kit, [
    probe.route(SERIAL_LINE), probe.port_out(register(4), 8), probe.port_out(register(1), RECEIVE), probe.say("ready"), probe.irq_wait(ms: 10000),
    @[probe.serial_read() for _ in range(24)], probe.serial_read(ms: 200), probe.port_out(register(1), 0),
  ])
  let running = guest.start(kit, guest.Machine())?
  let _ = session.play(running, [session.Await("ready"), session.Type(secret)])?
  let shown = guest.finish(running)?
  return Ok(shown) unless shown.ends_with("exit 0") and "=" in shown
  let got = [line.split("=")[1] for line in shown.split("\n") |> where { "=" in . } |> collect]
  let bytes_seen = [text for text in got if text not in ["ok", "timeout"]]
  let same = bytes_seen.join("") == bytes.from_text(secret).hex()
  Ok(f"received {bytes_seen.len()} in order {same}\nrest {got[0]} {got[-1]}")
}

proc output(kit: guest.Kit) -> Result[Str] {
  let lines = [f"{index} {guest.nonce(24)?.hex()}" for index in range(100)]
  let shown = guest.play(kit, [probe.say(line) for line in lines])?
  let expected = "probe\n" + lines.join("\n") + "\nend\nexit 0"
  Ok(f"complete {shown == expected}")
}

proc pause_wakeup(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [
    probe.route(SERIAL_LINE), probe.port_out(register(4), 8), probe.port_out(register(1), RECEIVE), probe.timer(1000000, vector: 80, periodic: true),
    probe.irq_wait(count: 3, vector: 80), probe.say("ready"), probe.irq_wait(ms: 20000), probe.serial_read(), probe.irq_clear(vector: 80),
    probe.irq_wait(count: 3, vector: 80), probe.say("woken"),
  ])
  let running = session.open(kit.subject, kit.dir, ["--api-sock", "api.sock"])?
  let machine = guest.Machine()
  let lines = session.play(running, [
    session.put("/boot-source", guest.boot_body(machine)?), session.start(), session.Await("ready"),
    session.change("/vm", "{\"state\":\"Paused\"}"), session.Type("k"), session.Sleep(100),
    session.change("/vm", "{\"state\":\"Resumed\"}"), session.Await("woken"),
  ])?
  let shown = guest.finish(running)?
  Ok(f"{lines.join("\n")}\n{shown}")
}

proc cancelled(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.timer(100000, periodic: true), probe.irq_wait(count: 5), probe.say("waiting"), probe.irq_wait(count: 1000000000, ms: 60000)])
  let running = guest.start(kit, guest.Machine(vcpus: 2))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await("waiting"), session.Interrupt("KILL"), session.Finish(3000)])?.join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "delivery" => guest.play(kit, [
      probe.route(SERIAL_LINE), probe.port_out(register(4), 8), probe.irq_count(), probe.port_out(register(1), TRANSMIT), probe.irq_wait(),
      probe.port_out(register(1), 0), probe.timer(100000, vector: 80), probe.irq_wait(vector: 80), probe.irq_count(vector: 80),
    ])
    "ack" => guest.play(kit, [
      probe.port_in(register(2)), probe.port_out(register(1), TRANSMIT), probe.port_in(register(2)), probe.port_in(register(2)),
      probe.port_out(register(0), 10), probe.port_in(register(2)), probe.port_in(register(2)), probe.port_out(register(1), 0), probe.port_in(register(2)),
    ])
    "timer" => guest.play(kit, [
      probe.tsc(probe.SCRATCH), probe.timer(100000, periodic: true), probe.irq_wait(count: 50), probe.tsc(probe.SCRATCH + 8),
      probe.ordered(probe.SCRATCH, probe.SCRATCH + 8), probe.ordered(probe.SCRATCH + 8, probe.SCRATCH), probe.timer(0), probe.pause(10), probe.irq_clear(),
      probe.pause(20), probe.irq_count(),
    ])
    "serial-in" => typed(kit)
    "serial-out" => output(kit)
    "shutdown" => guest.play(kit, [
      probe.start_cpu(1), probe.run_cpu(1, probe.SCRATCH, 1000000000000), probe.timer(10000, periodic: true), probe.say("last"), probe.reset(), probe.say("never"),
    ], machine: guest.Machine(vcpus: 2))
    "cancel" => cancelled(kit)
    "pause-wakeup" => pause_wakeup(kit)
    else => fail f"no case IRQ/{name}"
  }
}
