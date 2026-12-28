##! The API without a socket or a machine: api.xsh -- CASE.

use api.http
use api.routes
use contracts.machine
use told

pure request(method: Str, path: Str, body: Str) -> http.Request { http.Request(method:, path:, body: bytes.from_text(body)) }

pure phase(control: routes.Control) -> Str { match control.phase { routes.Configuring => "configuring", routes.Running => "running", routes.Paused => "paused" } }

# Pausing a paused machine may or may not be an effect, so only the phase counts.
pure effect(wanted: routes.Effect) -> Str {
  match wanted {
    routes.Start => " start"
    routes.Pause => ""
    routes.Resume => ""
    routes.ChangeLog(_) => " log"
    routes.Create(files) => f" create {files.state.display()} {files.memory.display()} {files.differential}"
    routes.Load(files) => f" load {files.state.display()} {files.memory.display()} {files.resume}"
    routes.ReplaceDrive(change) => f" replace {change.id} {change.path.display()}"
  }
}

pure answered(response: http.Response) -> Result[Str] {
  let fault = if response.status < 400 { "" } else if "fault_message" in response.body.decode_lossy() { " with a message" } else { " without a message" }
  Ok(f"{response.status}{fault}")
}

type Result2 = {control: routes.Control, line: Str}

# Performs a request with an effect that succeeds, or fails with failure.
proc act(control: routes.Control, method: Str, path: Str, body: Str, failure: Str? = null) -> Result[Result2] {
  let handled = routes.handle(control, request(method, path, body))?
  match handled.decision {
    routes.Reply(response) => Ok({control: handled.control, line: f"{method} {path}: {answered(response)?}, {phase(handled.control)}"})
    routes.Perform(wanted) => {
      let done = routes.completed(handled.control, wanted, failure)?
      let end = if done.ends { ", ends" } else { "" }
      Ok({control: done.control, line: f"{method} {path}:{effect(wanted)} {answered(done.response)?}, {phase(done.control)}{end}"})
    }
  }
}

const START = "{\"action_type\":\"InstanceStart\"}"
const PAUSED = "{\"state\":\"Paused\"}"
const RESUMED = "{\"state\":\"Resumed\"}"
const FILES = "{\"snapshot_path\":\"state\",\"mem_file_path\":\"memory\"}"
const BACKEND = "{\"snapshot_path\":\"state\",\"mem_backend\":{\"backend_type\":\"File\",\"backend_path\":\"memory\"}}"
const SETTINGS = "{\"vcpu_count\":2,\"mem_size_mib\":256}"
const BOOT = "{\"kernel_image_path\":\"kernel\",\"boot_args\":\"quiet\"}"

type Move = {method: Str, path: Str, body: Str, failure: Str? = null}

proc follow(moves: List[Move]) -> Result[routes.Control] {
  var control = routes.Control(id: "unit", phase: routes.Configuring, machine: machine.Machine())
  for {method, path, body, failure} in moves {
    let done = act(control, method, path, body, failure:)?
    control = done.control
    print (done.line)
  }
  Ok(control)
}

pure put(path: Str, body: Str, failure: Str? = null) -> Move { Move(method: "PUT", path:, body:, failure:) }

pure change(path: Str, body: Str, failure: Str? = null) -> Move { Move(method: "PATCH", path:, body:, failure:) }

proc state() {
  p"kernel".write("kernel")
  p"disk".write("disk")
  p"next".write("next")
  let drive = "{\"drive_id\":\"a\",\"path_on_host\":\"disk\",\"is_root_device\":false,\"is_read_only\":true}"
  let end = follow([
    change("/vm", PAUSED), put("/snapshot/create", FILES), put("/machine-config", SETTINGS), change("/machine-config", "{\"mem_size_mib\":128}"),
    change("/machine-config", "{\"vcpu_count\":3,\"track_dirty_pages\":true}"), change("/machine-config", "{}"), put("/boot-source", BOOT),
    put("/network-interfaces/net", "{\"iface_id\":\"net\",\"host_dev_name\":\"tap0\"}"), put("/vsock", "{\"guest_cid\":3,\"uds_path\":\"v.sock\"}"),
    put("/boot-source", BOOT.replace("kernel\"", with: "absent\"")), put("/drives/a", drive), put("/drives/b", drive), put("/drives/a", drive.replace("disk", with: "absent")),
    put("/actions", START, failure: "no host memory"), put("/actions", START), put("/actions", START), put("/machine-config", SETTINGS), put("/boot-source", BOOT), put("/drives/a", drive),
    put("/snapshot/create", FILES), put("/snapshot/load", FILES), change("/vm", PAUSED), change("/vm", PAUSED), put("/snapshot/create", FILES, failure: "no space"),
    put("/snapshot/create", FILES), put("/snapshot/create", FILES.replace("}", with: ",\"snapshot_type\":\"Diff\"}")), change("/drives/a", "{\"drive_id\":\"a\",\"path_on_host\":\"next\"}"), change("/drives/none", "{\"drive_id\":\"none\",\"path_on_host\":\"next\"}"),
    change("/vm", RESUMED), change("/vm", RESUMED), put("/nothing", "{}"),
  ])?
  print f"{end.machine.vcpus} processors, {end.machine.memory} bytes, {end.machine.drives.len()} drive, {end.machine.interfaces.len()} interface, vsock {end.machine.vsock != null}"
  print "restores"
  let _ = follow([put("/snapshot/load", FILES), change("/vm", RESUMED)])?
  let _ = follow([put("/snapshot/load", FILES.replace("}", with: ",\"resume_vm\":true}"))])?
  let _ = follow([put("/snapshot/load", BACKEND)])?
  let _ = follow([put("/snapshot/load", "{}"), put("/snapshot/load", FILES, failure: "not a snapshot")])?
}

pure shown(parsed: http.Parsed) -> Str {
  let requests = [f"{entry.method} {entry.path} {entry.body.len()}" for entry in parsed.requests]
  f"[{requests.join(", ")}]{if let failure = parsed.failure { f" failure {failure.status}" } else { "" }}"
}

pure cut(data: Bytes, size: Int) -> List[Bytes] {
  let count = (data.len() + size - 1) / size
  [data[index * size..if (index + 1) * size < data.len() { (index + 1) * size } else { data.len() }] for index in range(count)]
}

proc fed(name: Str, pieces: List[Bytes]) {
  var parser = http.Parser()
  var lines: List[Str] = []
  for piece in pieces {
    let parsed = http.feed(parser, piece)?
    parser = parsed.parser
    if parsed.failure != null or !parsed.requests.is_empty() { lines += [shown(parsed)] }
    if parsed.failure != null { break }
  }
  print f"{name}: {lines.join(" ")}"
}

proc fragmented() {
  let body = f"{{\"a\":\"{"é".repeat(40)?}\"}}"
  let length = bytes.from_text(body).len()
  let first = bytes.from_text(f"PUT /machine-config HTTP/1.1\r\nHost: localhost\r\ncontent-LENGTH: {length}\r\n\r\n{body}")
  let second = bytes.from_text("GET /version HTTP/1.1\r\n\r\n")
  let both = bytes.concat([first, second, first])
  fed("whole", [first])?
  for size in [1, 2, 7, 64] { fed(f"by {size}", cut(both, size))? }
  fed("together", [both])?
  let head = "PUT /actions HTTP/1.1\r\nContent-Length:"
  fed("largest body", [bytes.from_text(f"{head} {http.MAX_BODY}\r\n\r\n"), bytes.zero(http.MAX_BODY)?])?
  fed("larger body", [bytes.from_text(f"{head} {http.MAX_BODY + 1}\r\n\r\n")])?
  fed("negative length", [bytes.from_text(f"{head} -1\r\n\r\n")])?
  fed("length is text", [bytes.from_text(f"{head} ten\r\n\r\n")])?
  fed("huge length", [bytes.from_text(f"{head} 99999999999999999999\r\n\r\n")])?
  fed("no request", [b"hello\r\n\r\n"])?
  fed("unknown method", [b"BREW /version HTTP/1.1\r\n\r\n"])?
  fed("endless head", [bytes.from_text("a".repeat(1024)?) for _ in range(100)])?
  for response in [http.Response(status: 204), http.Response(status: 200, body: b"{\"a\":1}"), http.Response(status: 400, body: b"{}")] {
    let text = http.encode(response)?.decode_lossy()
    let lines = text.split("\r\n\r\n")[0].split("\r\n")
    let lengths = [line.split(":")[1].trim() for line in lines if line.lower().starts_with("content-length:")]
    let content = text.split("\r\n\r\n")[1]
    print f"answer {lines[0][..12]} length {if lengths.is_empty() { "0" } else { lengths[0] }} content {content}"
  }
}

match args[0] {
  "state" => state()?
  "fragmented" => fragmented()?
  else => { exit 2 }
}
