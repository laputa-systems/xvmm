use bus
use evidence
use guest
use player
use probe

assert args.len() == 2
assert !fp"{args[0]}".is_dir()?
assert fp"{args[1]}".is_dir()?
let files = evidence.files(p"conformance".resolve()?)?
let base = bus.space(1, offset: 148)
for name in args {
  let monitor = fp"{name}".resolve()?
  let subject = if monitor.is_dir()? { player.candidate(applet.current_exe()?, monitor) } else { player.firecracker(monitor) }
  tempdir dir {
    let kit = guest.Kit(subject:, files:, dir:)
    (dir / "disk").write(bytes.zero(32768)?)
    print $name
    let shown = guest.play(kit, [
      @bus.open(1), probe.write(base - 8, 16384), probe.write(base - 4, 4),
      @bus.by_port(1, offset: 148), probe.port_in(3324, width: 2), probe.port_in(3324),
      probe.read(base), probe.read(base, width: 2), probe.read(base, width: 1),
      probe.write(base - 8, 4), @bus.by_port(1, offset: 148), probe.port_in(3325), probe.read(base + 1, width: 1),
      probe.read(bus.space(1, offset: 3), width: 2),
      probe.write(base - 8, 20), probe.write(base + 1, 1, width: 1), bus.state(1),
      probe.port_out(3326, 3), bus.state(1),
    ], machine: guest.Machine(disks: [guest.Disk()], pci: true))?
    print $shown
    assert shown == [
      "probe", "5=00000040", "6=0040", "7=40", "8=00000040", "9=0040", "a=40",
      "d=20001440", "e=14", "f=14", "10=ffff", "13=01", "15=03", "end", "exit 0",
    ].join("\n")
  }
}
