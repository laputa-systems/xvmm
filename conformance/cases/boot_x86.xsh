##! Boot protocols, kernels and the ways a boot ends.

use guest
use kernel
use probe
use session

const PIT = 64

type Broken = {name: Str, image: Bytes}

pure register(index: Int) -> Int { probe.COM1 + index }

proc smp(kit: guest.Kit, count: Int) -> Result[Str] {
  let area = probe.SCRATCH
  let others = range(1, count) |> collect
  let machine = guest.Machine(vcpus: count, memory: 256)
  let bare = guest.play(kit, [
    probe.processor(), @[probe.start_cpu(id) for id in others], probe.start_cpu(count),
    @[probe.run_cpu(id, area, 100000) for id in others], probe.wait_memory(area, 100000 * (count - 1), width: 8, ms: 10000), probe.read(area, width: 8),
  ], machine:)?
  (kit.dir / "kernel").remove()
  Ok(f"{bare}\n{kernel.play(kit, "processors", {...machine, arguments: ""})?}")
}

proc asterinas(kit: guest.Kit) -> Result[Str] {
  (kit.files / "asterinas.elf").copy(to: kit.dir / "kernel")
  (kit.files / "asterinas-smoke.cpio.gz").copy(to: kit.dir / "initrd")
  let running = guest.start(kit, guest.Machine(
    vcpus: 2, memory: 1024, initrd: "initrd", arguments: "console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init",
  ))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await("ASTERINAS_PVH_BOOT_OK")])?.join("\n"))
}

proc arguments(kit: guest.Kit) -> Result[Str] {
  let secret = guest.nonce()?.hex()
  let shown = collect {
    for protocol in [guest.Pvh, guest.Linux] {
      yield guest.play(kit, [probe.info()], machine: guest.Machine(arguments: f"console=ttyS0 token={secret} quote=\"x y\""), protocol:)?
    }
  }
  guest.prepare(kit, [probe.say("ran")])
  let long = guest.Machine(arguments: "x".repeat(4096)?)
  Ok(f"{guest.conceal(shown.join("\n"), [secret])}\ntoo long: {guest.refusal(guest.start(kit, long)?)?}")
}

# Kernels that must be refused, after the good one they were made from.
proc refusals(kit: guest.Kit, images: List[Broken]) -> Result[Str] {
  let control = Broken(name: "control", image: (kit.dir / "kernel").read_bytes()?)
  let lines = collect {
    for {name, image} in [control, @images] {
      (kit.dir / "kernel").write(image)
      yield f"{name}: {guest.refusal(guest.start(kit, guest.Machine())?)?}"
    }
  }
  Ok(lines.join("\n"))
}

pure patched(image: Bytes, at: Int, value: Int) -> Result[Bytes] {
  Ok(bytes.concat([image[..at], bytes.pack_signed(value, 8, "little")?, image[at + 8..]]))
}

proc overlap(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("ran")], protocol: guest.Linux)
  let whole = (kit.dir / "kernel").read_bytes()?
  let address = 64 + 24
  refusals(kit, [
    {name: "first page", image: patched(whole, address, 0)?}, {name: "boot data", image: patched(whole, address, 28672)?},
    {name: "end of memory", image: patched(whole, address, 128 * 1048576 - 4096)?}, {name: "above memory", image: patched(whole, address, 4294967296)?},
    {name: "wrapped", image: patched(whole, address, -4096)?},
  ])
}

proc truncated(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("ran")])
  let whole = (kit.dir / "kernel").read_bytes()?
  refusals(kit, [
    {name: "identification", image: whole[..16]}, {name: "header", image: whole[..63]}, {name: "no segments", image: whole[..64]},
    {name: "segment", image: whole[..whole.len() / 2]}, {name: "offset", image: patched(whole, 64 + 8, 1073741824)?},
  ])
}

proc invalid(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("ran")])
  (kit.dir / "text").write("not a kernel")
  let machine = guest.Machine()
  let machines = [
    {name: "control", machine}, {name: "no kernel", machine: {...machine, kernel: "absent"}}, {name: "directory", machine: {...machine, kernel: "."}},
    {name: "text", machine: {...machine, kernel: "text"}}, {name: "no initrd", machine: {...machine, initrd: "absent"}},
    {name: "no disk", machine: {...machine, disks: [guest.Disk(file: "absent")]}},
  ]
  let lines = collect {
    for {name, machine: wrong} in machines {
      yield f"{name}: {guest.refusal(guest.start(kit, wrong)?)?}"
    }
  }
  Ok(lines.join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  match name {
    "linux" => {
      let secret = guest.nonce()?.hex()
      Ok(guest.conceal(kernel.play(kit, "arguments,timer", guest.Machine(arguments: f"token={secret}", memory: 256))?, [secret]))
    }
    "pvh" => guest.play(kit, [probe.info(), probe.cpuid(0), probe.processor()], machine: guest.Machine(memory: 256))
    "asterinas" => asterinas(kit)
    "initramfs" => {
      let secret = guest.nonce()?.hex()
      Ok(guest.conceal(kernel.play(kit, "token", guest.Machine(arguments: "", memory: 256), token: secret)?, [secret]))
    }
    "arguments" => arguments(kit)
    "smp1" => smp(kit, 1)
    "smp2" => smp(kit, 2)
    "smp4" => smp(kit, 4)
    "irq" => guest.play(kit, [
      probe.write(4273995776, 1), probe.read(4273995792), probe.port_in(33), probe.read(4276092976), probe.route(4), probe.port_out(register(4), 8),
      probe.port_out(register(1), 2), probe.irq_wait(), probe.port_out(register(1), 0), probe.write(4273995776, 24), probe.read(4273995792),
    ])
    "timer" => guest.play(kit, [
      probe.route(0), probe.port_out(PIT + 3, 52), probe.port_out(PIT, 0), probe.port_out(PIT, 16), probe.irq_wait(count: 20),
    ])
    "serial" => guest.play(kit, [
      probe.port_in(register(5)), probe.port_out(register(7), 90), probe.port_in(register(7)), probe.port_in(register(3)), probe.port_out(register(3), 131),
      probe.port_in(register(0)), probe.port_in(register(1)), probe.port_out(register(0), 1), probe.port_out(register(1), 0), probe.port_in(register(0)),
      probe.port_out(register(3), 3), probe.port_in(register(3)), probe.port_in(register(4)), probe.port_in(register(6)),
      probe.port_out(register(4), 24), probe.port_out(register(0), 65), probe.port_out(register(4), 8), probe.serial_read(ms: 100), probe.port_in(register(5)),
    ])
    "reboot" => guest.play(kit, [probe.say("before"), probe.port_in(100), probe.reset(), probe.say("after")])
    # The status is 1. About one time in fifty, Firecracker loses it to a race
    # between its threads and ends with 0: then freeze again.
    "shutdown" => guest.play(kit, [probe.say("before"), probe.triple_fault(), probe.say("after")], machine: guest.Machine(vcpus: 2))
    "invalid" => invalid(kit)
    "overlap" => overlap(kit)
    "truncated" => truncated(kit)
    else => fail f"no case BOOT-X86/{name}"
  }
}
