##! Machines for the probe guest and the transcript of a run.

use probe
use session

## How a kernel is entered.
export enum Protocol {
  Pvh,
  Linux,
}

## Everything a case needs: the monitor under test, an empty directory and the
## guest files by name.
export type Kit = {subject: session.Subject, dir: Path, files: Path}

## A drive; file is a name in the case directory.
export type Disk = {id: Str = "disk", file: Str = "disk", read_only: Bool = false, root: Bool = false, cache: Str? = null}

## A machine that runs the probe guest.
export type Machine = {
  vcpus: Int = 1,
  memory: Int = 128,
  kernel: Str = "kernel",
  arguments: Str = "console=ttyS0",
  initrd: Str? = null,
  disks: List[Disk] = [],
  tap: Str? = null,
  vsock: Bool = false,
  pci: Bool = false,
  dirty: Bool = false,
}

const PROBE_SCRIPT = 32768
const CONSOLE_WAIT = 30000

## Writes the probe image that runs the operations.
export proc prepare(kit: Kit, operations: List[probe.Op], protocol = Pvh, name = "kernel") -> Result[Unit, Error] {
  let template = (kit.files / (match protocol { Pvh => "probe-pvh", Linux => "probe-linux" })).read_bytes()?
  (kit.dir / name).write(probe.image(template, PROBE_SCRIPT, operations)?)
}

## The body that describes a drive.
export pure drive_body(disk: Disk) -> Result[Str, Error] {
  let cache = if let kind = disk.cache { f",\"cache_type\":{json.encode(kind)?}" } else { "" }
  Ok(f"{{\"drive_id\":{json.encode(disk.id)?},\"path_on_host\":{json.encode(disk.file)?},\"is_root_device\":{disk.root},\"is_read_only\":{disk.read_only}{cache}}}")
}

## The body that describes the boot source.
export pure boot_body(machine: Machine) -> Result[Str, Error] {
  let initrd = if let name = machine.initrd { f",\"initrd_path\":{json.encode(name)?}" } else { "" }
  Ok(f"{{\"kernel_image_path\":{json.encode(machine.kernel)?},\"boot_args\":{json.encode(machine.arguments)?}{initrd}}}")
}

## The body that describes processors and memory.
export pure machine_body(machine: Machine) -> Str {
  f"{{\"vcpu_count\":{machine.vcpus},\"mem_size_mib\":{machine.memory},\"track_dirty_pages\":{machine.dirty}}}"
}

## A complete configuration file.
export pure configuration(machine: Machine) -> Result[Str, Error] {
  let drives = [drive_body(disk)? for disk in machine.disks]
  let tap = if let name = machine.tap {
    f",\"network-interfaces\":[{{\"iface_id\":\"net\",\"host_dev_name\":{json.encode(name)?},\"guest_mac\":\"06:00:c0:a8:00:02\"}}]"
  } else { "" }
  let vsock = if machine.vsock { ",\"vsock\":{\"guest_cid\":3,\"uds_path\":\"v.sock\"}" } else { "" }
  Ok(f"{{\"boot-source\":{boot_body(machine)?},\"machine-config\":{machine_body(machine)},\"drives\":[{drives.join(",")}]{tap}{vsock}}}")
}

## Starts a machine from a configuration file, without an API.
export proc start(kit: Kit, machine: Machine, allowance: session.Allowance = {kvm: true, network: false}) -> Result[session.Session, Error] {
  (kit.dir / "machine.json").write(configuration(machine)?)
  let bus = if machine.pci { ["--enable-pci"] } else { [] }
  session.open(kit.subject, kit.dir, ["--no-api", "--config-file", "machine.json", @bus], allowance:)
}

## The probe's report: from its first line on, without the monitor's own log.
export pure report(console: Str) -> Str {
  var lines: List[Str] = []
  var started = false
  for line in console.replace("\r", with: "").split("\n") {
    if line == "probe" { started = true }
    if started and line != "" and "[anonymous-instance:" not in line { lines += [line] }
  }
  lines.join("\n")
}

## Runs a machine to its end and returns its report and exit status.
export proc finish(running: session.Session, ms = CONSOLE_WAIT) -> Result[Str, Error] {
  defer session.close(running)?
  let status = session.finished(running, ms)?
  Ok(report(session.console(running)?) + (if status == null { "\nstill running" } else { f"\nexit {status ?? 0}" }))
}

## Runs operations on a machine and returns the report.
export proc play(kit: Kit, operations: List[probe.Op], machine: Machine = Machine(), protocol = Pvh) -> Result[Str, Error] {
  prepare(kit, operations, protocol:)
  finish(start(kit, machine)?)
}

## How a monitor ends that must not start its machine.
export proc refusal(running: session.Session) -> Result[Str, Error] {
  defer session.close(running)?
  guard let status = session.finished(running, 10000)? else { return Ok("still running") }
  return Ok("accepted") when status == 0 or "probe" in session.console(running)?
  Ok(if status < 126 or status in [152, 153] { "refused" } else { f"crashed {status}" })
}

## Hides values that differ between runs. Each must appear at least once.
export pure conceal(text: Str, secrets: List[Str]) -> Str {
  var hidden = text
  for index in range(secrets.len()) { hidden = hidden.replace(secrets[index], with: f"<secret {index}>") }
  hidden
}

## Random bytes for one run.
export proc nonce(length = 16) -> Result[Bytes, Error] { random.secure_bytes(length) }
