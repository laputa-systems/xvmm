##! Machines for the probe guest and the transcript of a run.

use arm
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
const QUIET = ["--level", "Error"]
## How long a machine may run, in milliseconds.
export const CONSOLE_WAIT = 30000
const VSOCK = "{\"guest_cid\":3,\"uds_path\":\"v.sock\"}"

## Writes the probe image that runs the operations.
export proc prepare(kit: Kit, operations: List[probe.Op], protocol = Pvh, name = "kernel") -> Result[Unit, Error] {
  let template = (kit.files / (match protocol { Pvh => "probe-pvh", Linux => "probe-linux" })).read_bytes()?
  (kit.dir / name).write(probe.image(template, PROBE_SCRIPT, operations)?)
}

## Where the AArch64 probe's script block sits in its flat Image (guest/probe-arm64.S).
export const ARM64_SCRIPT = 32768

## Writes the AArch64 probe image that runs the operations: a flat arm64 Image
## loaded at the board's kernel load address, serial on the board's ns16550a.
export proc prepare_arm64(kit: Kit, operations: List[probe.Op], name = "kernel") -> Result[Unit, Error] {
  let template = (kit.files / "probe-arm64").read_bytes()?
  (kit.dir / name).write(probe.image(template, ARM64_SCRIPT, operations, uart: arm.UART)?)
}

## Runs operations on an AArch64 machine and returns the report.
export proc play_arm64(kit: Kit, operations: List[probe.Op], machine: Machine = Machine(), ms = CONSOLE_WAIT) -> Result[Str, Error] {
  prepare_arm64(kit, operations)
  finish(start(kit, machine)?, ms:)
}

## The words of a run, which logs only errors unless they name another level.
export pure logged(words: List[Str]) -> List[Str] { if "--level" in words { words } else { [@QUIET, @words] } }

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

pure tap_body(name: Str) -> Result[Str] {
  Ok(f"{{\"iface_id\":\"net\",\"host_dev_name\":{json.encode(name)?},\"guest_mac\":\"06:00:c0:a8:00:02\"}}")
}

## A complete configuration file.
export pure configuration(machine: Machine) -> Result[Str, Error] {
  let drives = [drive_body(disk)? for disk in machine.disks]
  let tap = if let name = machine.tap { f",\"network-interfaces\":[{tap_body(name)?}]" } else { "" }
  let vsock = if machine.vsock { f",\"vsock\":{VSOCK}" } else { "" }
  Ok(f"{{\"boot-source\":{boot_body(machine)?},\"machine-config\":{machine_body(machine)},\"drives\":[{drives.join(",")}]{tap}{vsock}}}")
}

## Starts a machine from a configuration file, without an API.
export proc start(kit: Kit, machine: Machine, words: List[Str] = [], allowance: session.Allowance = {kvm: true, network: false}) -> Result[session.Session, Error] {
  let bus = if machine.pci { ["--enable-pci"] } else { [] }
  from_file(kit, configuration(machine)?, words: [@bus, @words], allowance:)
}

## Starts a machine from the text of a configuration file.
export proc from_file(kit: Kit, text: Str, words: List[Str] = [], allowance: session.Allowance = {kvm: true, network: false}) -> Result[session.Session, Error] {
  (kit.dir / "machine.json").write(text)
  session.open(kit.subject, kit.dir, ["--no-api", "--config-file", "machine.json", @logged(words)], allowance:)
}

## Starts a monitor that is configured through its API.
export proc serve(kit: Kit, words: List[Str] = [], allowance: session.Allowance = {kvm: true, network: false}) -> Result[session.Session, Error] {
  for name in ["api.sock", "v.sock"] { (kit.dir / name).remove(missing_ok: true) }
  session.open(kit.subject, kit.dir, ["--api-sock", "api.sock", @logged(words)], allowance:)
}

## The requests that describe a machine.
export pure configure(machine: Machine) -> Result[List[session.Step], Error] {
  var steps = [session.put("/machine-config", machine_body(machine)), session.put("/boot-source", boot_body(machine)?)]
  for disk in machine.disks { steps += [session.put(f"/drives/{disk.id}", drive_body(disk)?)] }
  if let name = machine.tap { steps += [session.put("/network-interfaces/net", tap_body(name)?)] }
  if machine.vsock { steps += [session.put("/vsock", VSOCK)] }
  Ok(steps)
}

## Performs steps and adds what the guest reported and how the monitor ended.
export proc perform(running: session.Session, steps: List[session.Step], ms = CONSOLE_WAIT) -> Result[Str, Error] {
  match session.play(running, steps) {
    Ok(lines) => Ok([@lines, finish(running, ms:)?].join("\n"))
    Err(problem) => {
      session.close(running)
      Err(problem)
    }
  }
}

## The request that takes a full or partial snapshot.
export pure snapshot(kind = "Full", state = "state", memory = "memory") -> session.Step {
  session.put("/snapshot/create", f"{{\"snapshot_type\":\"{kind}\",\"snapshot_path\":\"{state}\",\"mem_file_path\":\"{memory}\"}}")
}

## The request that loads a snapshot; more holds further fields.
export pure restore(state = "state", memory = "memory", more = "") -> session.Step {
  session.put("/snapshot/load", f"{{\"snapshot_path\":\"{state}\",\"mem_backend\":{{\"backend_type\":\"File\",\"backend_path\":\"{memory}\"}}{more}}}")
}

## The request that pauses the machine.
export pure suspend() -> session.Step { session.change("/vm", "{\"state\":\"Paused\"}") }

## The request that lets a paused machine go on.
export pure proceed() -> session.Step { session.change("/vm", "{\"state\":\"Resumed\"}") }

## The probe's report without the monitor's own log: from its first line on, or
## everything when the guest was started by another monitor.
export pure report(console: Str) -> Str {
  var lines: List[Str] = []
  var started = "probe\n" not in console.replace("\r", with: "")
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
export proc play(kit: Kit, operations: List[probe.Op], machine: Machine = Machine(), protocol = Pvh, ms = CONSOLE_WAIT) -> Result[Str, Error] {
  prepare(kit, operations, protocol:)
  finish(start(kit, machine)?, ms:)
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
