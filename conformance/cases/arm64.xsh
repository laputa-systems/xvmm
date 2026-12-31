##! The Apple Silicon virtualization boundary: VM, processors, memory, exits and
##! interrupts through the AArch64 probe guest (guest/probe-arm64.S).

use arm
use guest
use probe
use session

const MIB = 1048576

proc cancel(kit: guest.Kit) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("waiting"), probe.pause(60000)])
  let running = guest.start(kit, guest.Machine(vcpus: 2))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await("waiting"), session.Interrupt("TERM"), session.Finish(3000)])?.join("\n"))
}

proc cleanup(kit: guest.Kit) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("one run")])
  let mine = ["kernel", "machine.json"]
  var lines: List[Str] = []
  for round in range(3) {
    lines += [f"round {round}", guest.finish(guest.start(kit, guest.Machine(vcpus: 2))?)?]
    lines += [f"left {entry.name}" for entry in fs.children(kit.dir)? if entry.name not in mine]
  }
  Ok(lines.join("\n"))
}

# The arm64 Image header: the magic at 0x38, then the load offset at 8.
proc bad_layout(kit: guest.Kit) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  let whole = (kit.dir / "kernel").read_bytes()?
  let images = [
    {name: "control", image: whole}, {name: "empty", image: b""}, {name: "garbage", image: guest.nonce(65536)?},
    {name: "header", image: whole[..40]}, {name: "magic", image: bytes.concat([whole[..56], b"\x00", whole[57..]])},
    {name: "offset", image: bytes.concat([whole[..8], bytes.pack_le(1073741824, 8)?, whole[16..]])},
  ]
  let lines = collect {
    for {name, image} in images {
      (kit.dir / "kernel").write(image)
      yield f"{name}: {guest.refusal(guest.start(kit, guest.Machine())?)?}"
    }
  }
  Ok(lines.join("\n"))
}

proc missing_capability(kit: guest.Kit) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  guest.refusal(guest.start(kit, guest.Machine(vcpus: 1024))?)
}

## Plays a case.
export proc play(family: Str, name: Str, kit: guest.Kit) -> Result[Str, Error] {
  fail f"no arm64 case {family}/{name}" unless family == "ABI"
  match name {
    "create" => guest.play_arm64(kit, [probe.say("created"), probe.processor(), arm.sysread(arm.CURRENT_EL)], machine: guest.Machine(vcpus: 2))
    "map" => guest.play_arm64(kit, [
      probe.write(arm.SCRATCH, 1234605616436508700, width: 8), probe.read(arm.SCRATCH, width: 8), probe.read(arm.SCRATCH + 1, width: 4),
      probe.write(arm.SCRATCH + 4095, 41394, width: 2), probe.dump(arm.SCRATCH + 4094, 4),
      probe.pattern(arm.BASE + 32 * MIB, 32 * MIB, 11), probe.check_pattern(arm.BASE + 32 * MIB, 32 * MIB, 11),
      probe.write(arm.BASE + 64 * MIB - 8, 72623859790382850, width: 8), probe.read(arm.BASE + 64 * MIB - 1, width: 1),
      probe.check_zero(arm.SCRATCH + 8192, MIB),
    ], machine: guest.Machine(memory: 64))
    "registers" => guest.play_arm64(kit, [
      arm.syswrite(arm.TPIDR, 305419896), arm.sysread(arm.TPIDR), arm.sysread(arm.CURRENT_EL),
      arm.syswrite(arm.CNTV_CTL, 0), arm.sysread(arm.CNTV_CTL),
    ])
    "run" => {
      let secret = guest.nonce(64)?
      let shown = guest.play_arm64(kit, [
        probe.copy(arm.SCRATCH, secret), probe.match_bytes(arm.SCRATCH, secret), probe.dump(arm.SCRATCH, 64),
        probe.add(arm.SCRATCH + 128, amount: 7), probe.add(arm.SCRATCH + 128, amount: 35), probe.read(arm.SCRATCH + 128, width: 8),
        probe.repeat(3, 5),
      ])?
      fail "the secret did not appear" unless secret.hex() in shown
      Ok(guest.conceal(shown, [secret.hex()]))
    }
    "exit" => guest.play_arm64(kit, [arm.psci(arm.PSCI_VERSION), probe.say("still running")])
    "cancel" => cancel(kit)
    "cleanup" => cleanup(kit)
    "bad-layout" => bad_layout(kit)
    "missing-capability" => missing_capability(kit)
    else => fail f"no arm64 case {family}/{name}"
  }
}
