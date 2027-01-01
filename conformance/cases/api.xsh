##! The HTTP API on the Unix socket.

use disk
use guest
use probe
use session
use virtio

const LINE = "\r\n"

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

# A guest that prints ready, then a line for each key, count times.
pure listener(count = 1) -> List[probe.Op] {
  let answers = collect { for index in range(count) { yield @[probe.serial_read(ms: 20000), probe.say(f"key {index}")] } }
  [probe.say("ready"), @answers]
}

proc ready(kit: guest.Kit, count = 1, machine: guest.Machine = guest.Machine()) -> Result[List[session.Step]] {
  guest.prepare(kit, listener(count:))
  Ok([@guest.configure(machine)?, session.start(), session.Await("ready")])
}

proc with_guest(kit: guest.Kit, steps: List[session.Step], count = 1) -> Result[Str] {
  let first = ready(kit, count:)?
  guest.perform(guest.serve(kit)?, [@first, @steps])
}

# Requests before the start, then proof that the machine still works.
proc before_start(kit: guest.Kit, steps: List[session.Step]) -> Result[Str] {
  let rest = ready(kit)?
  guest.perform(guest.serve(kit)?, [@steps, @rest, session.Type("x")])
}

proc patch_drive(kit: guest.Kit) -> Result[Str] {
  let contents = [guest.nonce(length: 4096)?, guest.nonce(length: 8192)?]
  (kit.dir / "disk").write(contents[0])
  (kit.dir / "other").write(contents[1])
  guest.prepare(kit, [
    @virtio.start(0), virtio.get(0, 256), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), contents[0][..512]), virtio.put(0, 100, 3),
    probe.say("ready"), probe.serial_read(ms: 20000), virtio.get(0, 96), virtio.get(0, 256),
    @disk.perform(0, 2, disk.Request(kind: disk.READ, sector: 9, address: at(1)))?, probe.match_bytes(at(1), contents[1][4608..5120]),
  ])
  guest.perform(guest.serve(kit)?, [
    @guest.configure(disk.machine())?, session.start(), session.Await("ready"),
    session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"absent\"}"),
    session.change("/drives/none", "{\"drive_id\":\"none\",\"path_on_host\":\"other\"}"),
    session.change("/drives/disk", "{\"drive_id\":\"other\",\"path_on_host\":\"other\"}"),
    session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"other\"}"), session.Type("x"),
  ])
}

proc created(kit: guest.Kit) -> Result[Str] {
  let shown = with_guest(kit, [
    guest.snapshot(), guest.suspend(), guest.snapshot(), session.get("/"), session.Absent("key 0"), guest.proceed(), session.Type("x"),
  ])?
  Ok(f"{shown}\nmemory {(kit.dir / "memory").metadata()?.size}\nstate {(kit.dir / "state").metadata()?.size > 0}")
}

proc loaded(kit: guest.Kit, load: List[session.Step]) -> Result[Str] {
  let first = ready(kit)?
  let source = guest.serve(kit)?
  let taken = session.play(source, [@first, guest.suspend(), guest.snapshot()])?
  session.close(source)
  let shown = guest.perform(guest.serve(kit)?, load)?
  Ok([@taken[-2..], shown].join("\n"))
}

proc override(kit: guest.Kit) -> Result[Str] {
  let contents = [guest.nonce(length: 4096)? for _ in range(2)]
  (kit.dir / "disk").write(contents[0])
  (kit.dir / "copy").write(contents[1])
  guest.prepare(kit, [
    @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), contents[0][..512]), probe.say("ready"),
    probe.serial_read(ms: 20000), @disk.perform(0, 2, disk.Request(kind: disk.READ, sector: 1, address: at(1)))?, probe.match_bytes(at(1), contents[1][512..1024]),
  ])
  let source = guest.serve(kit)?
  let taken = session.play(source, [@guest.configure(disk.machine())?, session.start(), session.Await("ready"), guest.suspend(), guest.snapshot()])?
  session.close(source)
  let shown = guest.perform(guest.serve(kit)?, [
    guest.restore(), session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"copy\"}"), guest.proceed(), session.Type("x"),
  ])?
  Ok(f"{taken[-1]}\n{shown}\noriginal unchanged {(kit.dir / "disk").read_bytes()? == contents[0]}")
}

proc fragmented(kit: guest.Kit) -> Result[Str] {
  let whole = session.encode(session.Request(method: "PUT", path: "/machine-config", body: guest.machine_body(guest.Machine(vcpus: 2))))
  let split = whole.find("\r\n\r\n") ?? 0
  let two = session.encode(session.Request(method: "GET", path: "/machine-config", body: null))
  before_start(kit, [
    session.Raw([whole[..3], whole[3..30], whole[30..split + 1], whole[split + 1..split + 4], whole[split + 4..split + 9], whole[split + 9..]]),
    session.Raw([two[..-1], two[-1..]]), session.Raw([whole[..split + 4], whole[split + 4..]]),
  ])
}

## One raw request line, with an optional explicit Content-Length.
export pure raw(method: Str, path: Str, body = "", length: Int? = null) -> session.Step {
  let size = length ?? bytes.from_text(body).len()
  session.Raw([f"{method} {path} HTTP/1.1{LINE}Host: localhost{LINE}Content-Length: {size}{LINE}{LINE}{body}"])
}

## Requests for features outside the contract, by name; null when the name is unknown.
export pure foreign(name: Str) -> List[session.Step]? {
  match name {
    "uefi" => [session.put("/boot-source", "{\"kernel_image_path\":\"kernel\",\"firmware_path\":\"kernel\"}"), session.put("/firmware", "{\"path\":\"kernel\"}")]
    "vhost-user" => [session.put("/drives/a", "{\"drive_id\":\"a\",\"is_root_device\":false,\"socket\":\"vhost.sock\"}")]
    "async" => [session.put("/drives/a", "{\"drive_id\":\"a\",\"path_on_host\":\"kernel\",\"is_root_device\":false,\"io_engine\":\"Async\"}")]
    "gdb" => [session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128,\"gdb_socket_path\":\"gdb.sock\"}")]
    "cpu-template" => [
      session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128,\"cpu_template\":\"T2\"}"),
      session.put("/cpu-config", "{\"cpuid_modifiers\":[],\"msr_modifiers\":[]}"),
    ]
    "mmds" => [
      session.put("/mmds", "{\"a\":\"b\"}"), session.put("/mmds/config", "{\"network_interfaces\":[]}"), session.change("/mmds", "{\"a\":\"c\"}"), session.get("/mmds"),
    ]
    "balloon" => [
      session.put("/balloon", "{\"amount_mib\":8,\"deflate_on_oom\":true}"), session.get("/balloon"), session.change("/balloon", "{\"amount_mib\":4}"),
      session.get("/balloon/statistics"),
    ]
    "pmem" => [session.put("/pmem/a", "{\"id\":\"a\",\"path_on_host\":\"kernel\",\"root_device\":false,\"read_only\":true}")]
    "hotplug" => [
      session.put("/hotplug/memory", "{\"total_size_mib\":1024}"), session.get("/hotplug/memory"),
      session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128,\"pcie_hotplug_ports\":2}"),
    ]
    "entropy" => [session.put("/entropy", "{}")]
    "rate-limit" => [
      session.put("/drives/a", "{\"drive_id\":\"a\",\"path_on_host\":\"kernel\",\"is_root_device\":false,\"rate_limiter\":{\"ops\":{\"size\":10,\"refill_time\":100}}}"),
    ]
    "huge-pages" => [session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128,\"huge_pages\":\"2M\"}")]
    "passthrough" => [session.put("/device-passthrough/a", "{\"id\":\"a\",\"path\":\"/dev/null\"}")]
    else => null
  }
}

proc external_state(kit: guest.Kit) -> Result[Str] {
  let restored = loaded(kit, [guest.restore(), guest.proceed(), session.Type("x")])?
  # The header of a Firecracker state file, then bytes that belong to no version.
  (kit.dir / "state").write(bytes.concat([bytes.pack_le(508934814873944064, 8)?, guest.nonce(length: 32768)?]))
  (kit.dir / "memory").write(bytes.zero(134217728)?)
  let shown = guest.perform(guest.serve(kit)?, [guest.restore()], ms: 300)?
  Ok(f"{restored}\n{shown.replace("still running", with: "running")}")
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  if name.starts_with("refuse-") {
    if let steps = foreign(name[7..]) {
      return before_start(kit, steps)
    }
  }
  match name {
    "get-instance" => with_guest(kit, [session.get("/"), session.get("/version"), guest.suspend(), session.get("/"), guest.proceed(), session.get("/"), session.Type("x")])
    "get-machine" => before_start(kit, [
      session.get("/machine-config"), session.put("/machine-config", "{\"vcpu_count\":2,\"mem_size_mib\":256}"), session.get("/machine-config"),
      session.change("/machine-config", "{\"track_dirty_pages\":true}"), session.get("/machine-config"),
      session.put("/machine-config", "{\"vcpu_count\":2,\"mem_size_mib\":128,\"smt\":true,\"track_dirty_pages\":false,\"huge_pages\":\"None\",\"pcie_hotplug_ports\":0,\"cpu_template\":\"None\"}"),
      session.get("/machine-config"), session.change("/machine-config", "{\"mem_size_mib\":256}"), session.get("/machine-config"),
    ])
    "put-machine" => {
      guest.prepare(kit, [probe.start_cpu(1), probe.start_cpu(2), probe.start_cpu(3), probe.info()])
      guest.perform(guest.serve(kit)?, [
        session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":512,\"smt\":false}"), session.put("/machine-config", "{\"vcpu_count\":3,\"mem_size_mib\":192}"),
        session.put("/machine-config", "{\"vcpu_count\":0,\"mem_size_mib\":128}"), session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":0}"),
        session.put("/machine-config", "{\"mem_size_mib\":128}"), session.get("/machine-config"),
        session.put("/boot-source", guest.boot_body(guest.Machine())?), session.start(),
      ])
    }
    "put-boot" => {
      guest.prepare(kit, [probe.info()])
      guest.prepare(kit, [probe.say("the other kernel")], name: "other")
      (kit.dir / "disk0").write(guest.nonce(length: 3000)?)
      let shown = guest.perform(guest.serve(kit)?, [
        session.put("/boot-source", guest.boot_body(guest.Machine(kernel: "other"))?), session.put("/boot-source", guest.boot_body(guest.Machine(kernel: "absent"))?),
        session.put("/boot-source", guest.boot_body(guest.Machine(arguments: "console=ttyS0 second", initrd: "absent"))?),
        session.put("/boot-source", "{\"kernel_image_path\":\"kernel\"}"), session.put("/boot-source", guest.boot_body(guest.Machine(arguments: "console=ttyS0 third"))?), session.start(),
      ])?
      Ok(shown)
    }
    "put-drive" => {
      let data = guest.nonce(length: 4096)?
      (kit.dir / "disk").write(data)
      (kit.dir / "other").write(bytes.zero(8192)?)
      guest.prepare(kit, [virtio.get(0, 256), virtio.get(1, 8), @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), data[..512])])
      let other = guest.Disk(file: "other")
      guest.perform(guest.serve(kit)?, [
        @guest.configure(guest.Machine())?, session.put("/drives/disk", guest.drive_body(other)?), session.put("/drives/disk", guest.drive_body({...other, file: "absent"})?),
        session.put("/drives/wrong", guest.drive_body(guest.Disk())?), session.put("/drives/disk", guest.drive_body(guest.Disk())?),
        session.put("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"disk\",\"is_root_device\":false,\"cache_type\":\"Unsafe\",\"io_engine\":\"Sync\",\"rate_limiter\":null}"),
        session.start(),
      ])
    }
    "patch-drive" => patch_drive(kit)
    "start" => {
      let rest = ready(kit)?
      guest.perform(guest.serve(kit)?, [session.get("/"), session.start(), @rest, session.get("/"), session.Type("x")])
    }
    "pause" => with_guest(kit, [guest.suspend(), session.Type("x"), session.Absent("key 0"), session.get("/"), guest.proceed(), session.Await("key 0")])
    "resume" => with_guest(kit, [
      guest.suspend(), guest.proceed(), session.Type("x"), session.Await("key 0"), guest.suspend(), session.Type("y"), session.Absent("key 1"), guest.proceed(),
    ], count: 2)
    "create" => created(kit)
    "load" => loaded(kit, [
      session.get("/"), session.put("/snapshot/load", "{\"snapshot_path\":\"state\"}"), guest.restore(), session.get("/"), guest.proceed(), session.Type("x"),
    ])
    "override" => override(kit)
    "fragmented" => fragmented(kit)
    "method" => before_start(kit, [
      raw("DELETE", "/machine-config"), raw("POST", "/machine-config", body: "{}"), raw("HEAD", "/"), raw("OPTIONS", "/"), raw("get", "/"),
      session.put("/", "{}"), session.get("/actions"), session.get("/boot-source"), raw("PATCH", "/boot-source", body: "{}"),
    ])
    "route" => before_start(kit, [
      session.get("/nothing"), session.get(""), session.put("/drives", "{}"), session.put("/drives/", "{}"),
      session.put("/drives/a/b", guest.drive_body(guest.Disk(id: "a"))?), session.get("/machine-config?x=1"),
    ])
    "body" => before_start(kit, [
      session.put("/machine-config", ""), session.put("/machine-config", "{"), session.put("/machine-config", "[]"), session.put("/machine-config", "null"),
      session.put("/machine-config", "{\"vcpu_count\":\"1\",\"mem_size_mib\":128}"), session.put("/machine-config", "{\"vcpu_count\":1.5,\"mem_size_mib\":128}"),
      session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128}}"), session.put("/machine-config", "{\"vcpu_count\":-1,\"mem_size_mib\":128}"),
      raw("PUT", "/machine-config", body: "{\"vcpu_count\":1,\"mem_size_mib\":128}", length: -1), raw("GET", "/machine-config", body: "{}"),
      session.Raw([f"PUT /machine-config HTTP/1.1{LINE}Host: localhost{LINE}{LINE}"]), session.Raw([f"GET / HTTP/9.9{LINE}{LINE}"]),
    ])
    "disconnect" => before_start(kit, [
      session.Drop([]), session.Drop([f"PUT /machine-config HTTP/1.1{LINE}Content-Le"]), session.Drop([f"PUT /machine-config HTTP/1.1{LINE}Content-Length: 50{LINE}{LINE}{{\"vcpu"]),
      session.Drop([session.encode(session.Request(method: "GET", path: "/", body: null))]), session.get("/"),
    ])
    "repeated" => with_guest(kit, [session.start(), guest.proceed(), guest.suspend(), guest.suspend(), guest.proceed(), guest.proceed(), session.start(), session.Type("x")])
    "unsupported" => before_start(kit, [
      session.get("/vm/config"), session.put("/metrics", "{\"metrics_path\":\"metrics\"}"), session.put("/serial", "{\"serial_out_path\":\"serial\"}"),
      session.put("/actions", "{\"action_type\":\"SendCtrlAltDel\"}"), session.put("/actions", "{\"action_type\":\"FlushMetrics\"}"), session.put("/actions", "{\"action_type\":\"Halt\"}"),
    ])
    "refuse-nested" => guest.play(kit, [probe.cpuid_bits(1, 2, 32), probe.cpuid_bits(2147483649, 2, 4)])
    # The memory file exists, so taking its path for a file would load it.
    "refuse-uffd" => loaded(kit, [
      session.put("/snapshot/load", "{\"snapshot_path\":\"state\",\"mem_backend\":{\"backend_type\":\"Uffd\",\"backend_path\":\"memory\"}}"),
    ])
    "refuse-external-state" => external_state(kit)
    else => fail f"no case API/{name}"
  }
}
