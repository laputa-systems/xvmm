##! What each API request means. This module decides; the event loop performs.

use api.config
use api.http
use contracts.errors
use contracts.machine
use host.files
use lifecycle.log

## The lifecycle the API reports.
export enum Phase { Configuring, Running, Paused }

## All the API knows. machine is final once the phase leaves Configuring.
## configured records that a configuring write was accepted, even when the
## resulting description is unchanged: a snapshot load is refused afterwards.
## Firecracker records its boot-path flag before applying a request that
## reaches its controller, so it also refuses a load after a failure there;
## XVMM leaves a rejected request with no effect and records nothing.
export type Control = {id: Str, phase: Phase, machine: machine.Machine, configured: Bool = false}

## PUT /snapshot/create.
export type SnapshotFiles = {state: Path, memory: Path, differential: Bool}

## Unsupported backends must fail as loads before any path is opened.
export enum MemoryBackend { File, Uffd, SharedMemfd }

## PUT /snapshot/load.
export type LoadFiles = {state: Path, memory: Path, resume: Bool, track_dirty_pages: Bool, backend: MemoryBackend = File}

## A drive whose host file a running guest continues on.
export type DriveChange = {id: Str, path: Path}

## PUT /logger. Null leaves that part as it is.
export type LogChange = {path: Path?, level: log.Level?, show_level: Bool? = null, show_origin: Bool? = null}

## Work only the event loop can do.
export enum Effect {
  Start,
  Pause,
  Resume,
  ChangeLog(LogChange),
  Create(SnapshotFiles),
  Load(LoadFiles),
  ReplaceDrive(DriveChange),
}

## The answer, or the work that comes before it.
export enum Decision { Reply(http.Response), Perform(Effect) }

## Native operations complete with a generation or an extension fault.
export enum Operation { Inspect(Str), Publish(Str, Str?), Restore(Str, Str) }

type PublishBody = {slot: Str, if_generation: Str?}
type RestoreBody = {slot: Str, generation: Str}

## The extension never exposes host paths in error messages.
export pure refused(status: Int, code: Str) -> http.Response {
  let response = answer({fault_message: code, code})
  {...response, status}
}

## Dispatches the native namespace before the Firecracker route table.
export pure snapshot(request: http.Request) -> Result[Operation?, Error] {
  if request.path != "/xvmm/v1/snapshots" and !request.path.starts_with("/xvmm/v1/snapshots/") { return Ok(null) }
  let invalid = errors.VmmError.Invalid("snapshot request")
  let parts = request.path.split("/")
  if parts.len() != 5 { return Err(invalid) }
  let name = parts[4]
  if request.method == "GET" and request.body.is_empty() {
    if !valid_slot(name) { return Err(invalid) }
    return Ok(Inspect(name))
  }
  if request.method != "PUT" { return Err(invalid) }
  let value = json.decode(request.body.utf8()?)?
  if name == "create" {
    let body = value.require_exact(PublishBody)?
    if !valid_slot(body.slot) or value.require(Map[Any])?.keys().len() != 2 { return Err(invalid) }
    if let prior = body.if_generation { if !valid_generation(prior) { return Err(invalid) } }
    return Ok(Publish(body.slot, body.if_generation))
  }
  if name != "load" { return Err(invalid) }
  let body = value.require_exact(RestoreBody)?
  if !valid_slot(body.slot) or !valid_generation(body.generation) { return Err(invalid) }
  Ok(Restore(body.slot, body.generation))
}

## One component, disjoint from staging names.
export pure valid_slot(name: Str) -> Bool { rx"^[a-z0-9][a-z0-9_-]{0,63}$".matches(name) }

pure valid_generation(value: Str) -> Bool { rx"^[0-9a-f]{32}$".matches(value) }

## A rejected phase transition never starts a load.
export pure allowed(control: Control, operation: Operation) -> Bool {
  match operation {
    Inspect(_) => true
    Publish(_, _) => control.phase == Paused
    Restore(_, _) => control.phase == Configuring and !control.configured
  }
}

## The control state after a request and what to do now.
export type Handled = {control: Control, decision: Decision}

## The control state after an effect and the answer to its request. ends stops
## the monitor with status 1 once the answer is sent.
export type Completed = {control: Control, response: http.Response, ends: Bool = false}

const VERSION = "v1.19.0"

type ActionBody = {action_type: Str}
type MachinePatch = {vcpu_count: Int?, mem_size_mib: Int?, smt: Bool?, track_dirty_pages: Bool?}
type DrivePatch = {drive_id: Str, path_on_host: Str?, rate_limiter: Map[Any]?}
type LoggerBody = {log_path: Str?, level: Str?, show_level: Bool?, show_log_origin: Bool?, module: Str?}
type VmBody = {state: Str}
type CreateBody = {snapshot_type: Str?, snapshot_path: Str, mem_file_path: Str, sync_snapshot_files: Bool?}
type Backend = {backend_path: Str, backend_type: Str}
type LoadBody = {
  snapshot_path: Str,
  mem_file_path: Str?,
  mem_backend: Backend?,
  enable_diff_snapshots: Bool?,
  track_dirty_pages: Bool?,
  resume_vm: Bool?,
  clock_realtime: Bool?,
}

enum Method { Get, Put, Patch, Delete }

enum Resource {
  EmptyPath, VersionResource, MachineConfigResource, BootSourceResource, DrivesResource,
  NetworkInterfacesResource, VsockResource, ActionsResource, LoggerResource, SnapshotResource, VmResource,
  BalloonResource, CpuConfigResource, DevicePassthroughResource, EnclaveResource, EntropyResource,
  MetricsResource, MmdsResource, PmemResource, SerialResource, FirmwareResource, HotplugResource, UnknownResource,
}

enum SnapshotOperation { CreateSnapshot, LoadSnapshot }

enum SnapshotKind { FullSnapshot, DiffSnapshot }


enum ActionKind { StartAction, FlushMetricsAction, SendCtrlAltDelAction, UnknownAction }

enum VmState { PausedVm, ResumedVm, UnknownVm }


pure request_method(text: Str) -> Result[Method, Error] {
  match text {
    "GET" => Ok(Get)
    "PUT" => Ok(Put)
    "PATCH" => Ok(Patch)
    "DELETE" => Ok(Delete)
    else => Err(errors.VmmError.Invalid(text))
  }
}

pure resource(head: Str) -> Resource {
  match head {
    "" => EmptyPath
    "version" => VersionResource
    "machine-config" => MachineConfigResource
    "boot-source" => BootSourceResource
    "drives" => DrivesResource
    "network-interfaces" => NetworkInterfacesResource
    "vsock" => VsockResource
    "actions" => ActionsResource
    "logger" => LoggerResource
    "snapshot" => SnapshotResource
    "vm" => VmResource
    "balloon" => BalloonResource
    "cpu-config" => CpuConfigResource
    "device-passthrough" => DevicePassthroughResource
    "enclave" => EnclaveResource
    "entropy" => EntropyResource
    "metrics" => MetricsResource
    "mmds" => MmdsResource
    "pmem" => PmemResource
    "serial" => SerialResource
    "firmware" => FirmwareResource
    "hotplug" => HotplugResource
    else => UnknownResource
  }
}

pure snapshot_operation(text: Str) -> Result[SnapshotOperation, Error] {
  match text {
    "create" => Ok(CreateSnapshot)
    "load" => Ok(LoadSnapshot)
    else => Err(errors.VmmError.Invalid(f"snapshot {text}"))
  }
}

pure snapshot_kind(text: Str) -> Result[SnapshotKind, Error] {
  match text {
    "Full" => Ok(FullSnapshot)
    "Diff" => Ok(DiffSnapshot)
    else => Err(errors.VmmError.Invalid(f"snapshot type {text}"))
  }
}

pure backend_kind(text: Str) -> Result[MemoryBackend, Error] {
  match text {
    "File" => Ok(File)
    "Uffd" => Ok(Uffd)
    "SharedMemfd" => Ok(SharedMemfd)
    else => Err(errors.VmmError.Invalid(f"memory backend {text}"))
  }
}

pure action_kind(text: Str) -> ActionKind {
  match text {
    "InstanceStart" => StartAction
    "FlushMetrics" => FlushMetricsAction
    "SendCtrlAltDel" => SendCtrlAltDelAction
    else => UnknownAction
  }
}

pure vm_state(text: Str) -> VmState {
  match text {
    "Paused" => PausedVm
    "Resumed" => ResumedVm
    else => UnknownVm
  }
}

pure fault(message: Str) -> http.Response {
  let text = match json.encode({fault_message: message}) {
    Ok(encoded) => encoded
    Err(_) => "{}"
  }
  http.Response(status: 400, body: bytes.from_text(text))
}

pure reply(control: Control, response: http.Response) -> Handled { Handled(control: control, decision: Reply(response)) }
pure perform(control: Control, effect: Effect) -> Handled { Handled(control: control, decision: Perform(effect)) }
pure empty() -> http.Response { http.Response(status: 204) }
pure bad(message: Str) -> Result[Handled, Error] { Err(errors.VmmError.Invalid(message)) }
pure no(message: Str) -> Result[Handled, Error] { Err(errors.VmmError.Unsupported(message)) }
pure wrong(message: Str) -> Result[Handled, Error] { Err(errors.VmmError.State(message)) }

## Encodes a successful API response.
export pure answer(value: Any) -> http.Response {
  match json.encode(value) {
    Ok(text) => http.Response(status: 200, body: bytes.from_text(text))
    Err(_) => fault("the answer could not be encoded")
  }
}

pure segments(path: Str) -> List[Str] {
  var trimmed = path
  while trimmed.starts_with("/") { trimmed = trimmed[1..] }
  if trimmed.is_empty() { return [] }
  let parts = trimmed.split("/")
  if parts.len() > 0 and parts[parts.len() - 1].is_empty() { return parts[..parts.len() - 1] }
  parts
}

proc check_file(path: Path, writable: Bool) -> Result[Unit, Error] {
  let file = files.open(path, writable:)?
  file.close()
}

proc decide_get(control: Control, resource: Resource, rest: List[Str], request: http.Request) -> Result[Handled, Error] {
  if !request.body.is_empty() { return bad("GET request cannot have a body") }
  match resource {
    EmptyPath => {
      if !rest.is_empty() { return bad(f"GET {request.path}") }
      let state = match control.phase {
        Configuring => "Not started"
        Running => "Running"
        Paused => "Paused"
      }
      return Ok(reply(control, answer({id: control.id, state: state, vmm_version: VERSION, app_name: "Firecracker"})))
    }
    VersionResource => {
      if !rest.is_empty() { return bad(f"GET {request.path}") }
      return Ok(reply(control, answer({firecracker_version: VERSION})))
    }
    MachineConfigResource => {
      if !rest.is_empty() { return bad(f"GET {request.path}") }
      return Ok(reply(control, answer({
        vcpu_count: control.machine.vcpus, mem_size_mib: control.machine.memory / machine.MEBIBYTE,
        smt: control.machine.smt, track_dirty_pages: control.machine.track_dirty_pages, huge_pages: "None", pcie_hotplug_ports: 0,
      })))
    }
    BalloonResource => return no(f"GET {request.path}")
    EnclaveResource => return no(f"GET {request.path}")
    MmdsResource => return no(f"GET {request.path}")
    HotplugResource => {
      if rest == ["memory"] { return no(f"GET {request.path}") }
      return bad(f"GET {request.path}")
    }
    VmResource => {
      if rest == ["config"] { return no(f"GET {request.path}") }
      return bad(f"GET {request.path}")
    }
    else => return bad(f"GET {request.path}")
  }
}

proc decide_put(control: Control, resource: Resource, rest: List[Str], request: http.Request) -> Result[Handled, Error] {
  if request.body.is_empty() { return bad("Empty PUT request") }
  let text = request.body.utf8()?
  let value = json.decode(text)?
  match resource {
    ActionsResource => {
      if !rest.is_empty() { return bad(f"PUT {request.path}") }
      let action = value.require_exact(ActionBody)?
      match action_kind(action.action_type) {
        StartAction => {
          return wrong("the machine has started") unless control.phase == Configuring
          return Ok(perform(control, Start))
        }
        FlushMetricsAction => return no("action")
        SendCtrlAltDelAction => return no("action")
        UnknownAction => return bad("action")
      }
    }
    MachineConfigResource => {
      if !rest.is_empty() { return bad(f"PUT {request.path}") }
      return wrong("the machine has started") unless control.phase == Configuring
      let fields = config.filtered(config.MachineFields, value)?
      let body = fields.require_exact(config.MachineBody)?
      let described = config.with_machine(control.machine, body)?
      return Ok(reply({...control, machine: described, configured: true}, empty()))
    }
    BootSourceResource => {
      if !rest.is_empty() { return bad(f"PUT {request.path}") }
      return wrong("the machine has started") unless control.phase == Configuring
      let fields = config.filtered(config.BootFields, value)?
      let body = fields.require_exact(config.BootBody)?
      if body.kernel_image_path.is_empty() { return bad("a boot source needs kernel_image_path") }
      check_file(fp"{body.kernel_image_path}", false)?
      if let initrd = body.initrd_path { check_file(fp"{initrd}", false)? }
      let described = config.with_boot(control.machine, body)?
      return Ok(reply({...control, machine: described, configured: true}, empty()))
    }
    DrivesResource => {
      return wrong("the machine has started") unless control.phase == Configuring
      if rest.is_empty() { return bad("the ID cannot be empty") }
      if rest.len() != 1 { return bad(f"PUT {request.path}") }
      let id = config.check_id(rest[0])?
      let fields = config.filtered(config.DriveFields, value)?
      let body = fields.require_exact(config.DriveBody)?
      if body.drive_id != id { return bad("The id from the path does not match the id from the body") }
      guard let host = body.path_on_host else { return bad("a drive needs path_on_host") }
      check_file(fp"{host}", !(body.is_read_only ?? false))?
      let described = config.with_drive(control.machine, body)?
      return Ok(reply({...control, machine: described, configured: true}, empty()))
    }
    NetworkInterfacesResource => {
      return wrong("the machine has started") unless control.phase == Configuring
      if rest.is_empty() { return bad("the ID cannot be empty") }
      if rest.len() != 1 { return bad(f"PUT {request.path}") }
      let id = config.check_id(rest[0])?
      let fields = config.filtered(config.InterfaceFields, value)?
      let body = fields.require_exact(config.InterfaceBody)?
      if body.iface_id != id { return bad("The id from the path does not match the id from the body") }
      let described = config.with_interface(control.machine, body)?
      return Ok(reply({...control, machine: described, configured: true}, empty()))
    }
    VsockResource => {
      if !rest.is_empty() { return bad(f"PUT {request.path}") }
      return wrong("the machine has started") unless control.phase == Configuring
      let fields = config.filtered(config.VsockFields, value)?
      let body = fields.require_exact(config.VsockBody)?
      let described = config.with_vsock(control.machine, body)?
      return Ok(reply({...control, machine: described, configured: true}, empty()))
    }
    LoggerResource => {
      if !rest.is_empty() { return bad(f"PUT {request.path}") }
      return wrong("the machine has started") unless control.phase == Configuring
      let body = value.require_exact(LoggerBody)?
      if body.module != null { return no("logger module filter") }
      let path: Path? = if let name = body.log_path { fp"{name}" } else { null }
      let level = if let name = body.level { log.threshold(name)? } else { null }
      return Ok(perform(control, ChangeLog(LogChange(path: path, level: level, show_level: body.show_level, show_origin: body.show_log_origin))))
    }
    SnapshotResource => {
      if rest.is_empty() { return bad("Missing snapshot operation type") }
      if rest.len() != 1 { return bad(f"PUT {request.path}") }
      let operation = snapshot_operation(rest[0])?
      match operation {
        CreateSnapshot => {
          return wrong("the machine is not paused") unless control.phase == Paused
          let body = value.require_exact(CreateBody)?
          if body.sync_snapshot_files == false { return no("unsynchronized snapshot files") }
          let kind = snapshot_kind(body.snapshot_type ?? "Full")?
          let files = SnapshotFiles(
            state: fp"{body.snapshot_path}", memory: fp"{body.mem_file_path}", differential: kind == DiffSnapshot,
          )
          return Ok(perform(control, Create(files)))
        }
        LoadSnapshot => {
          return wrong("the machine has started") unless control.phase == Configuring
          return bad("the machine is configured") if control.configured
          let fields = config.filtered(config.SnapshotLoadFields, value)?
          let body = fields.require_exact(LoadBody)?
          if body.clock_realtime ?? false { return no("clock_realtime") }
          var backend_path: Str? = null
          var source = File
          if let backend = body.mem_backend {
            backend_path = backend.backend_path
            source = backend_kind(backend.backend_type)?
          }
          let file_path = body.mem_file_path
          if backend_path != null and file_path != null { return bad("too many memory backends") }
          if backend_path == null and file_path == null { return bad("missing memory backend") }
          let memory = if backend_path != null { backend_path } else { file_path }
          let files = LoadFiles(
            state: fp"{body.snapshot_path}", memory: fp"{memory ?? ""}", backend: source,
            resume: body.resume_vm ?? false,
            track_dirty_pages: (body.enable_diff_snapshots ?? false) or (body.track_dirty_pages ?? false),
          )
          return Ok(perform(control, Load(files)))
        }
      }
    }
    BalloonResource => return no(f"PUT {request.path}")
    CpuConfigResource => return no(f"PUT {request.path}")
    DevicePassthroughResource => return no(f"PUT {request.path}")
    EnclaveResource => return no(f"PUT {request.path}")
    EntropyResource => return no(f"PUT {request.path}")
    MetricsResource => return no(f"PUT {request.path}")
    MmdsResource => return no(f"PUT {request.path}")
    PmemResource => return no(f"PUT {request.path}")
    SerialResource => return no(f"PUT {request.path}")
    FirmwareResource => return no(f"PUT {request.path}")
    HotplugResource => {
      if rest == ["memory"] { return no(f"PUT {request.path}") }
      return bad(f"PUT {request.path}")
    }
    else => return bad(f"PUT {request.path}")
  }
}

proc decide_patch(control: Control, resource: Resource, rest: List[Str], request: http.Request) -> Result[Handled, Error] {
  if request.body.is_empty() { return bad("Empty PATCH request") }
  let text = request.body.utf8()?
  let value = json.decode(text)?
  match resource {
    MachineConfigResource => {
      if !rest.is_empty() { return bad(f"PATCH {request.path}") }
      return wrong("the machine has started") unless control.phase == Configuring
      let fields = config.filtered(config.MachineFields, value)?
      let body = fields.require_exact(MachinePatch)?
      if body.vcpu_count == null and body.mem_size_mib == null and body.smt == null and body.track_dirty_pages == null {
        return bad("Empty PATCH request")
      }
      let update = config.MachineBody(
        vcpu_count: body.vcpu_count ?? control.machine.vcpus,
        mem_size_mib: body.mem_size_mib ?? (control.machine.memory / machine.MEBIBYTE),
        smt: body.smt ?? control.machine.smt, track_dirty_pages: body.track_dirty_pages ?? control.machine.track_dirty_pages,
      )
      let described = config.with_machine(control.machine, update)?
      return Ok(reply({...control, machine: described, configured: true}, empty()))
    }
    VmResource => {
      if !rest.is_empty() { return bad(f"PATCH {request.path}") }
      let body = value.require_exact(VmBody)?
      match vm_state(body.state) {
        PausedVm => {
          if control.phase == Configuring { return wrong("the machine has not started") }
          if control.phase == Paused { return Ok(reply(control, empty())) }
          return Ok(perform(control, Pause))
        }
        ResumedVm => {
          if control.phase == Configuring { return wrong("the machine has not started") }
          if control.phase == Running { return Ok(reply(control, empty())) }
          return Ok(perform(control, Resume))
        }
        UnknownVm => return bad(f"vm state {body.state}")
      }
    }
    DrivesResource => {
      if rest.is_empty() { return bad("the ID cannot be empty") }
      if rest.len() != 1 { return bad(f"PATCH {request.path}") }
      let id = config.check_id(rest[0])?
      let fields = config.filtered(config.DriveUpdateFields, value)?
      let body = fields.require_exact(DrivePatch)?
      if body.rate_limiter != null { return no("rate limiters") }
      if body.drive_id != id { return bad("The id from the path does not match the id from the body") }
      if control.phase == Configuring { return wrong("the machine has not started") }
      guard let host = body.path_on_host else { return bad("a drive update needs path_on_host") }
      var found = false
      var writable = true
      for drive in control.machine.drives {
        if drive.id == id {
          found = true
          writable = !drive.read_only
        }
      }
      if !found { return bad(f"no drive {id}") }
      check_file(fp"{host}", writable)?
      return Ok(perform(control, ReplaceDrive(DriveChange(id: id, path: fp"{host}"))))
    }
    NetworkInterfacesResource => return no("rate limiters")
    BalloonResource => return no(f"PATCH {request.path}")
    MmdsResource => return no(f"PATCH {request.path}")
    PmemResource => return no(f"PATCH {request.path}")
    HotplugResource => {
      if rest == ["memory"] { return no(f"PATCH {request.path}") }
      return bad(f"PATCH {request.path}")
    }
    else => return bad(f"PATCH {request.path}")
  }
}

proc decide_delete(resource: Resource, request: http.Request) -> Result[Handled, Error] {
  match resource {
    DrivesResource => return no("hot unplug")
    PmemResource => return no("hot unplug")
    NetworkInterfacesResource => return no("hot unplug")
    DevicePassthroughResource => return no("hot unplug")
    else => return bad(f"DELETE {request.path}")
  }
}

## Decides one request. A kernel, initial disk or drive file that cannot be
## opened is refused here, before the machine starts. An interface is only
## described; its TAP is opened with the start.
export proc handle(control: Control, request: http.Request) -> Result[Handled, Error] {
  let parts = segments(request.path)
  let head = if parts.len() > 0 { parts[0] } else { "" }
  let rest: List[Str] = if parts.len() > 1 { parts[1..] } else { [] }
  let target = resource(head)
  let outcome = match request_method(request.method) {
    Ok(method) => match method {
      Get => decide_get(control, target, rest, request)
      Put => decide_put(control, target, rest, request)
      Patch => decide_patch(control, target, rest, request)
      Delete => decide_delete(target, request)
    }
    Err(_) => bad(request.method)
  }
  match outcome {
    Ok(handled) => Ok(handled)
    Err(problem) => Ok(Handled(control: control, decision: Reply(fault(problem.message))))
  }
}

## Turns the outcome of an effect into the new phase and the answer. failure
## is the message of the error that stopped the effect: the phase stays, the
## answer is 400 with a fault_message. A failed load, or an effect whose
## failure leaves the process unable to continue, also ends the monitor.
export pure completed(control: Control, effect: Effect, failure: Str?, terminal = false) -> Result[Completed, Error] {
  if let problem = failure {
    let ends = if terminal { true } else { match effect { Load(_) => true, else => false } }
    return Ok(Completed(control: control, response: fault(problem), ends: ends))
  }
  match effect {
    Start => Ok(Completed(control: {...control, phase: Running}, response: empty()))
    Pause => Ok(Completed(control: {...control, phase: Paused}, response: empty()))
    Resume => Ok(Completed(control: {...control, phase: Running}, response: empty()))
    ChangeLog(_) => Ok(Completed(control: control, response: empty()))
    Create(_) => Ok(Completed(control: control, response: empty()))
    Load(files) => Ok(Completed(control: {...control, phase: if files.resume { Running } else { Paused }}, response: empty()))
    ReplaceDrive(_) => Ok(Completed(control: control, response: empty()))
  }
}
