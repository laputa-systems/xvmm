##! The Apple Silicon virtualization boundary: VM, processors, memory, exits and
##! interrupts through the AArch64 probe guest (guest/probe-arm64.S).
##!
##! One case has a documented Hypervisor.framework deviation: ABI/registers
##! reads CNTV_CTL_EL0 after writing 0 over CNTV_CVAL_EL0 = 0. Linux KVM stores
##! the written value with ISTATUS cleared and computes ISTATUS only while ENABLE
##! is set, so it reads 0; Hypervisor.framework computes ISTATUS on every read
##! (CVAL 0 is in the past, so 4) and refuses CNTHCTL_EL2, so the monitor cannot
##! trap the read. expected.json carries the darwin-arm64 value 4; the contract
##! value 0 stays the KVM witness.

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

# Boots the pinned arm64 Linux Image with the arm64 initramfs: the kernel
# brings itself up from the device tree and the init powers the machine off.
proc boot(kit: guest.Kit) -> Result[Str] {
  (kit.files / "vmlinux-6.1.155.aarch64").copy(to: kit.dir / "kernel")
  (kit.files / "arm64-initramfs.cpio").copy(to: kit.dir / "initrd")
  let running = guest.start(kit, guest.Machine(
    vcpus: 2, memory: 256, kernel: "kernel", initrd: "initrd", arguments: "console=ttyS0 quiet loglevel=0 rdinit=/init",
  ))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await("xvmm init"), session.Finish(20000)])?.join("\n"))
}

# Kernels that must be refused, after the control probe image that runs.
proc invalid_kernel(kit: guest.Kit) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  let control = (kit.dir / "kernel").read_bytes()?
  let whole = (kit.files / "vmlinux-6.1.155.aarch64").read_bytes()?
  let images = [
    {name: "control", image: control}, {name: "empty", image: b""}, {name: "garbage", image: guest.nonce(65536)?},
    {name: "header", image: whole[..40]}, {name: "magic", image: bytes.concat([whole[..56], b"\x00", whole[57..]])},
  ]
  let lines = collect {
    for {name, image} in images {
      (kit.dir / "kernel").write(image)
      yield f"{name}: {guest.refusal(guest.start(kit, guest.Machine(vcpus: 1, memory: 256, kernel: "kernel", arguments: "console=ttyS0"))?)?}"
    }
  }
  Ok(lines.join("\n"))
}

# The hypervisor entitlement is bound to the runtime's code signature: a copy
# of the runtime signed again ad hoc with no entitlements is refused, while the
# signed runtime boots the same probe image as the control. macOS has no other
# way to run a binary without the entitlement.
proc entitlement_refusal(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  let control = guest.finish(guest.start(kit, guest.Machine())?)?
  let runtime = fp"{kit.subject.binds[0]}"
  let source = kit.subject.binds[2]
  let stripped = kit.dir / "runtime"
  runtime.copy(to: stripped)?
  stripped.chmod(0o755)
  let argv = ["/usr/bin/codesign", "-s", "-", "--force", stripped.display()]
  let done = run.capture --text --timeout=30s @argv
  fail f"codesign could not re-sign the runtime copy: {done.stderr}" unless done.status.ok
  let subject = session.Subject(
    name: kit.subject.name, program: kit.subject.program,
    binds: [stripped.display(), "/runtime", source, "/subject/src"],
  )
  let refused = guest.refusal(guest.start({...kit, subject: subject}, guest.Machine())?)?
  Ok(f"control: {if "probe" in control { "accepted" } else { "refused" }}\nstripped: {refused}")
}

## Plays a case.
export proc play(family: Str, name: Str, kit: guest.Kit) -> Result[Str, Error] {
  if family == "BOOT-ARM" {
    match name {
      "hvf-linux" => { return boot(kit) }
      "invalid" => { return invalid_kernel(kit) }
      else => { fail f"no arm64 case {family}/{name}" }
    }
  }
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
    # CNTV_CTL_EL0 reads 0 under KVM and 4 under Hypervisor.framework, which
    # computes ISTATUS unconditionally; see the module doc and expected.json.
    "registers" => guest.play_arm64(kit, [
      arm.syswrite(arm.TPIDR, 305419896), arm.sysread(arm.TPIDR), arm.sysread(arm.CURRENT_EL),
      arm.syswrite(arm.CNTV_CTL, 0), arm.sysread(arm.CNTV_CTL),
    ])
    # The EL1 virtual timer (PPI 27) of the GICv3: one delivery, then a
    # periodic stream, then stop, clear and stay quiet.
    "interrupt" => guest.play_arm64(kit, [
      arm.irq_count(), arm.timer(200000), arm.irq_wait(), arm.timer(200000, periodic: true),
      arm.irq_wait(count: 20), arm.timer(0), arm.irq_clear(), probe.pause(20), arm.irq_count(),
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
    "entitlement-refusal" => entitlement_refusal(kit)
    else => fail f"no arm64 case {family}/{name}"
  }
}
