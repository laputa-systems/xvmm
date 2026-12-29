##! The virtualization boundary: VM, processors, memory, exits and interrupts.

use evidence
use guest
use probe
use session

const MIB = 1048576
const UNUSED = 3489660928
const RUNTIME = 0

proc cancel(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("waiting"), probe.pause(60000)])
  let running = guest.start(kit, guest.Machine(vcpus: 2))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await("waiting"), session.Interrupt("TERM"), session.Finish(3000)])?.join("\n"))
}

proc cleanup(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("one run")])
  let mine = ["kernel", "machine.json"]
  var lines: List[Str] = []
  for round in range(3) {
    lines += [f"round {round}", guest.finish(guest.start(kit, guest.Machine(vcpus: 2))?)?]
    lines += [f"left {entry.name}" for entry in fs.children(kit.dir)? if entry.name not in mine]
  }
  Ok(lines.join("\n"))
}

proc bad_layout(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("ran")])
  let whole = (kit.dir / "kernel").read_bytes()?
  let images = [
    {name: "control", image: whole}, {name: "empty", image: b""}, {name: "garbage", image: guest.nonce(65536)?}, {name: "header", image: whole[..40]},
    {name: "half header table", image: whole[..70]}, {name: "half segment", image: whole[..100000]},
    {name: "wrong order", image: bytes.concat([whole[..5], b"\x02", whole[6..]])},
  ]
  let lines = collect {
    for {name, image} in images {
      (kit.dir / "kernel").write(image)
      yield f"{name}: {guest.refusal(guest.start(kit, guest.Machine())?)?}"
    }
  }
  Ok(lines.join("\n"))
}

proc kvm_api(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("waiting"), probe.pause(60000)])
  let running = guest.start(kit, guest.Machine(vcpus: 2))?
  defer session.close(running)?
  fail "the guest did not start" unless session.printed(running, "waiting")?
  let targets = session.descriptors(running)?
  Ok([f"{name}: {name in targets}" for name in ["anon_inode:kvm-vm", "anon_inode:kvm-vcpu:0", "anon_inode:kvm-vcpu:1", "anon_inode:kvm-vcpu:2"]].join("\n"))
}

# The pinned XSH runtime links the Crabc sysroot: static PIE, static TLS, immediate
# binding, no interpreter or shared libraries, and Crabc's libc objects in the
# binary. The KVM boundary runs on it through the probe guest.
proc crabc_runtime(kit: guest.Kit) -> Result[Str, Error] {
  let home = process.script_path()?.resolve()?.parent()
  let pin = evidence.runtime(home)?
  let binary = fp"{kit.subject.binds[RUNTIME]}"
  let info = elf.inspect(binary)?
  let data = binary.read_bytes()?
  let markers = data.find(b"crabc-core/src/resolver.rs") != null and data.find(b"crabc-core/src/vdso.rs") != null
  let report = guest.play(kit, [probe.say("created"), probe.processor(), probe.cpuid(1073741824)], machine: guest.Machine(vcpus: 2))?
  Ok([
    f"runtime pinned {hash.sha256(binary)?.hex() == pin.sha256}",
    f"static pie {info.type == "shared" and info.interpreter == "" and info.needed.is_empty()}",
    f"static tls {"flags:static-tls" in info.flags}",
    f"bind now {"flags:bind-now" in info.flags}",
    f"crabc libc marker {markers}",
    @report.lines(),
  ].join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  let near = probe.SCRATCH
  match name {
    "create" => guest.play(kit, [probe.say("created"), probe.processor(), probe.cpuid(1073741824)], machine: guest.Machine(vcpus: 2))
    "map" => guest.play(kit, [
      probe.write(near, 1234605616436508700, width: 8), probe.read(near, width: 8), probe.read(near + 1, width: 4),
      probe.write(near + 4095, 41394, width: 2), probe.dump(near + 4094, 4),
      probe.pattern(32 * MIB, 32 * MIB, 11), probe.check_pattern(32 * MIB, 32 * MIB, 11),
      probe.write(64 * MIB - 8, 72623859790382850, width: 8), probe.read(64 * MIB - 1, width: 1), probe.check_zero(near + 8192, MIB),
    ], machine: guest.Machine(memory: 64))
    "registers" => guest.play(kit, [
      probe.rdmsr(27), probe.rdmsr(631), probe.rdmsr(767), probe.rdmsr(3221225600), probe.rdmsr(372), probe.rdmsr(3221225602),
      probe.wrmsr(3221225730, 19088743), probe.rdmsr(3221225730), probe.read(4276093776), probe.read(4276093792), probe.info(),
    ])
    "run" => {
      let secret = guest.nonce(64)?
      let shown = guest.play(kit, [
        probe.copy(near, secret), probe.match_bytes(near, secret), probe.dump(near, 64), probe.add(near + 128, amount: 7),
        probe.add(near + 128, amount: 35), probe.read(near + 128, width: 8), probe.port_out(128, 1), probe.repeat(3, 5),
      ])?
      fail "the secret did not appear" unless secret.hex() in shown
      Ok(guest.conceal(shown, [secret.hex()]))
    }
    "exit" => guest.play(kit, [
      @[probe.port_in(1296, width:) for width in [1, 2, 4]], @[probe.port_out(1296, 85, width:) for width in [1, 2, 4]],
      @[probe.read(UNUSED, width:) for width in [1, 2, 4, 8]], @[probe.write(UNUSED, 119, width:) for width in [1, 2, 4, 8]],
      probe.read(UNUSED, width: 8), probe.port_in(probe.COM1 + 7), probe.say("still running"),
    ])
    "interrupt" => guest.play(kit, [
      probe.irq_count(), probe.timer(200000), probe.irq_wait(), probe.timer(200000, periodic: true), probe.irq_wait(count: 20),
      probe.timer(0), probe.irq_clear(), probe.pause(20), probe.irq_count(),
    ])
    "cancel" => cancel(kit)
    "cleanup" => cleanup(kit)
    "bad-layout" => bad_layout(kit)
    "missing-capability" => {
      guest.prepare(kit, [probe.say("ran")])
      guest.refusal(guest.start(kit, guest.Machine(), allowance: {kvm: false, network: false})?)
    }
    "kvm-api" => kvm_api(kit)
    "crabc-runtime" => crabc_runtime(kit)
    else => fail f"no case ABI/{name}"
  }
}
