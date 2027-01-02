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
##!
##! The VSOCK family runs on the arm64 probe with lib/socket_arm, lib/virtio_arm
##! and cases/arm64_vsock: the socket device is the board's virtio-mmio device
##! with the host connected through a Unix socket; the snapshot case needs
##! snapshots, which the arm64 monitor does not offer yet.
##!
##! CFG drive-ro, drive-rw, update and limits and API put-drive and patch-drive
##! run with the arm64 block device: a running machine swaps a drive backing
##! (PATCH /drives/{id}), which pulses the device line and moves the transport
##! generation, and the driver sees the new capacity and bytes. Their
##! transcripts are this board's contract (its device-tree info lines and the
##! arm64 operation indices).
##!
##! The RAM family runs on the arm64 probe (cases/arm64_ram): the device buffers
##! sit in the arm64 RAM and the arm64 board's RAM is one contiguous range from
##! arm.BASE, so `hole` checks both of its ends instead of the x86 low/high
##! split, `zero` checks the zeros up to the device tree at the top of RAM, and
##! the transcripts are this board's contract (its device-tree info lines and
##! operation indices).
##!
##! The VQ family runs on the arm64 probe with lib/virtio_arm, lib/disk_arm and
##! cases/arm64_vq: the split-queue scenarios of VQ with the arm64 memory map and
##! the board's GIC line 34 for device 0 (no IOAPIC route, so the operation
##! indices differ from x86). The malformed case runs the block unit's
##! short-headers mode: the seccomp guard around it exists only on Linux.
##!
##! The BLK family runs the block device through the arm64 guest addresses
##! (lib/virtio_arm, lib/disk_arm, cases/arm64_blk): the virtio-mmio frames sit
##! at the x86 window addresses, the queues above the probe scratch memory, and
##! the board's GIC SPIs 2 upward carry the device lines; the transcripts are
##! this board's own contract, frozen from the Hypervisor.framework run (the
##! operation indices differ from x86 because the arm64 transport setup has no
##! IOAPIC route).
##!
##! The probe reads the device tree the monitor hands it in x0: `info` reports
##! the FDT magic, the /chosen bootargs and initrd window and the /memory range
##! (byte-wise big-endian reads; with the MMU off memory is Device and an
##! unaligned multi-byte load faults). `start_cpu` calls PSCI CPU_ON and waits
##! for the started processor's entry to report ready. CFG config-file, machine
##! and boot and API put-machine and put-boot use them.
##!
##! Network is off unless asked for and refused when asked for: the arm64 board
##! has no network device, so NET disabled runs the default machine and NET
##! refuse requires the refusal from the config file and the API.
##!
##! The PROVENANCE cases frozen here (candidate, wrong, missing, hung,
##! recognition, runtime, exec-chain, sysroot) run the AArch64 probe on the
##! evaluator's own riddle and match the contract transcripts. runtime: the
##! runtime bound into the sandbox is the ad-hoc signed copy the evaluator made
##! at use from the verified unsigned pin, so its digest is compared with the
##! derived digest recorded then (xsh.sha256 in the signed cache) and the copy
##! must carry the hypervisor entitlement. exec-chain is the Darwin exec chain:
##! macOS has no /proc, so the process table names the monitor's executable and
##! lsof names its text mappings; the sandbox permits no other program than the
##! bound signed runtime. sysroot is the Darwin runtime binary: the Mach-O copy
##! of the pinned unsigned release, its header, linked libraries, codesign
##! ad-hoc signature and entitlements; it is not the Crabc-linked static PIE
##! ELF the Linux runtime is.
##!
##! The IRQ cases are the arm64 board's own contract: the EL1 virtual timer
##! PPI 27 through the GICv3, the ns16550a console read and write, PSCI
##! SYSTEM_OFF and the monitor's pause/resume, with transcripts frozen from the
##! Hypervisor.framework run (the x86 IOAPIC/LAPIC and port-based probe does not
##! apply).
##!
##! The API cases frozen here need no device and no x86 probe operation: the
##! socket carrier, request grammar, machine description, pause/resume and the
##! refusals of features outside the contract; their transcripts equal the
##! Firecracker reference. API refuse-nested reads the guest's ID_AA64MMFR4_EL1
##! (its NV field reports FEAT_NV/FEAT_NV2, none here) and API refuse-pci
##! checks that --enable-pci refuses at startup (exit 152), PCI being an x86
##! board feature; API cases needing snapshots or the x86 probe memory report
##! stay blocked.
##!
##! BOOT-ARM hvf-devices boots the pinned kernel with the arm64 initramfs and an
##! 8 KiB virtio-mmio disk: Linux binds the virtio block device from the board's
##! device tree (16 512-byte blocks), the init runs and the machine powers off.
##!
##! The BOOT-ARM dtb, kernel, gic, timer, serial, smp, initramfs and shutdown
##! transcripts are the board's own contract frozen from the Hypervisor.framework
##! run on Apple Silicon: each waits for one line of the pinned 6.1.155 kernel
##! log (device tree model, version, GICv3 redistributor of CPU1, architected
##! timer, 8250 console, SMP bring-up, initramfs /init, PSCI power-off) and
##! stops the monitor with TERM or lets the power-off end the run. The GIC and
##! timer addresses come from this board's device tree, so QEMU virt is not a
##! witness for them.

use arm
use cases.api
use cases.arm64_blk
use cases.arm64_ram
use cases.arm64_sec
use cases.arm64_vq
use cases.arm64_vsock
use disk_arm as disk
use evidence
use guest
use probe
use session
use virtio_arm as virtio

const MIB = 1048576

pure at(index: Int) -> Int { virtio.DATA + index * 65536 }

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

# Boots the pinned arm64 kernel on the board and waits for one line of its
# kernel log: the board's device tree, GICv3, architected timer, serial console
# and SMP as Linux discovers them. Then the monitor is stopped with TERM.
proc kernel_log(kit: guest.Kit, line: Str) -> Result[Str, Error] {
  (kit.files / "vmlinux-6.1.155.aarch64").copy(to: kit.dir / "kernel")
  let running = guest.start(kit, guest.Machine(
    vcpus: 2, memory: 256, kernel: "kernel", arguments: "console=ttyS0 panic=-1",
  ))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await(line), session.Interrupt("TERM"), session.Finish(3000)])?.join("\n"))
}

# Boots the pinned arm64 kernel with the arm64 initramfs on the board and waits
# for one line of the boot; the init powers the machine off, so the run ends
# with its exit status.
proc kernel_init(kit: guest.Kit, line: Str) -> Result[Str, Error] {
  (kit.files / "vmlinux-6.1.155.aarch64").copy(to: kit.dir / "kernel")
  (kit.files / "arm64-initramfs.cpio").copy(to: kit.dir / "initrd")
  let running = guest.start(kit, guest.Machine(
    vcpus: 2, memory: 256, kernel: "kernel", initrd: "initrd", arguments: "console=ttyS0 panic=-1 rdinit=/init",
  ))?
  defer session.close(running)?
  Ok(session.play(running, [session.Await(line), session.Finish(20000)])?.join("\n"))
}

# The pinned arm64 kernel with the arm64 initramfs and a virtio-mmio disk on the
# board: Linux binds the virtio block device from the device tree, the init runs
# and the machine powers off.
proc hvf_devices(kit: guest.Kit) -> Result[Str, Error] {
  (kit.files / "vmlinux-6.1.155.aarch64").copy(to: kit.dir / "kernel")
  (kit.files / "arm64-initramfs.cpio").copy(to: kit.dir / "initrd")
  (kit.dir / "disk").write(bytes.zero(8192)?)
  let running = guest.start(kit, guest.Machine(
    vcpus: 2, memory: 256, kernel: "kernel", initrd: "initrd", arguments: "console=ttyS0 panic=-1 rdinit=/init", disks: [guest.Disk()],
  ))?
  defer session.close(running)?
  Ok(session.play(running, [
    session.Await("virtio_blk virtio0: [vda] 16 512-byte logical blocks"), session.Await("xvmm init"), session.Finish(20000),
  ])?.join("\n"))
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

# The configuration file and command line, without an API socket: the same
# parser and validator as the Linux monitor.
pure cfg_boot(rest = "") -> Str { f"\"boot-source\":{{\"kernel_image_path\":\"kernel\",\"boot_args\":\"console=ttyS0\"{rest}}}" }

pure cfg_machine(vcpus = 1, memory = 128, rest = "") -> Str { f"\"machine-config\":{{\"vcpu_count\":{vcpus},\"mem_size_mib\":{memory}{rest}}}" }

pure cfg_whole(boot_part = "", machine_part = "", drives = "", rest = "") -> Str {
  let parts = [if boot_part == "" { cfg_boot() } else { boot_part }, if machine_part == "" { cfg_machine() } else { machine_part }, f"\"drives\":[{drives}]"]
  f"{{{parts.join(",")}{rest}}}"
}

pure cfg_drive(fields: Str) -> Str { f"{{\"is_root_device\":false,\"is_read_only\":true{fields}}}" }

# How the monitor alone ends, and whether it said anything.
proc cfg_command(kit: guest.Kit, words: List[Str], ms = 5000) -> Result[Str] {
  let running = session.open(kit.subject, kit.dir, guest.logged(words))?
  defer session.close(running)?
  let status = session.finished(running, ms)?
  let said = f"{session.console(running)?}{session.errors(running)?}".trim() != ""
  let state = if status == null { "still running" } else if status in [0, 152, 153] { f"exit {status ?? 0}" } else { "refused" }
  Ok(f"{words.join(" ").replace("x".repeat(65)?, with: "<65>")}: {state}, output {said}")
}

proc cfg_commands(kit: guest.Kit, all: List[List[Str]], ms = 5000) -> Result[Str] {
  let lines = collect { for words in all { yield cfg_command(kit, words, ms:)? } }
  Ok(lines.join("\n"))
}

type CfgText = {name: Str, text: Str}

# How the monitor ends for each configuration file, after the control probe image.
proc cfg_files(kit: guest.Kit, texts: List[CfgText], words: List[Str] = []) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("ran")])
  let lines = collect {
    for {name, text} in [{name: "control", text: cfg_whole()}, @texts] { yield f"{name}: {guest.refusal(guest.from_file(kit, text, words:)?)?}" }
  }
  Ok(lines.join("\n"))
}

proc cfg_api_socket(kit: guest.Kit) -> Result[Str] {
  let running = guest.serve(kit)?
  let first = session.play(running, [session.get("/version")])?
  let kind = (kit.dir / "api.sock").metadata()?.kind
  let second = {...kit, dir: kit.dir / "second"}
  second.dir.mkdir()
  let elsewhere = guest.serve(second)?
  let both = session.play(elsewhere, [session.get("/")])?
  session.close(elsewhere)
  session.close(running)
  let again = cfg_command(kit, ["--api-sock", "api.sock"])?
  Ok([@first, f"kind {kind}", @both, again, cfg_command(kit, ["--api-sock", "absent/api.sock"])?].join("\n"))
}

proc cfg_identity(kit: guest.Kit) -> Result[Str] {
  let shown = collect {
    for id in ["a", "Guest-7", "x".repeat(64)?] {
      let running = guest.serve(kit, words: ["--id", id])?
      yield @session.play(running, [session.get("/")])?
      session.close(running)
    }
  }
  let refused = cfg_commands(kit, [["--api-sock", "one.sock", "--id", id] for id in ["", "a b", "a_b", "../a", "x".repeat(65)?]])?
  Ok([@shown, refused].join("\n"))
}

proc cfg_oversized(kit: guest.Kit) -> Result[Str] {
  let padding = " ".repeat(60000)?
  let body = f"{padding}{guest.machine_body(guest.Machine())}"
  let normal = guest.perform(guest.serve(kit)?, [
    session.put("/machine-config", body), session.put("/machine-config", body[30000..]), session.get("/machine-config"),
  ], ms: 100)?
  let small = guest.perform(guest.serve(kit, words: ["--http-api-max-payload-size", "100"])?, [
    session.put("/machine-config", guest.machine_body(guest.Machine())), session.put("/machine-config", f"{body[59900..]}"), session.get("/version"),
  ], ms: 100)?
  Ok(f"{normal}\n{small}")
}

type CfgLog = {name: Str, words: List[Str], steps: List[session.Step]}

# Where the monitor's own messages go. The messages themselves are free.
proc cfg_logs(kit: guest.Kit, runs: List[CfgLog]) -> Result[Str] {
  guest.prepare_arm64(kit, [probe.say("ready"), arm.uart_read(ms: 20000)])
  let lines = collect {
    for {name, words, steps} in runs {
      (kit.dir / "log").write("")
      let running = guest.serve(kit, words:)?
      let shown = guest.perform(running, [@steps, @guest.configure(guest.Machine())?, session.start(), session.Await("ready"), session.start(), session.Type("x")])?
      yield f"{name}\n{shown}\nlog {if (kit.dir / "log").read_text()? == "" { "empty" } else { "written" }}"
    }
  }
  Ok(lines.join("\n"))
}

proc cfg_wrong_state(kit: guest.Kit) -> Result[Str] {
  (kit.dir / "disk").write(bytes.zero(4096)?)
  guest.prepare_arm64(kit, [probe.say("ready"), arm.uart_read(ms: 20000)])
  let one = guest.Machine()
  guest.perform(guest.serve(kit)?, [
    guest.suspend(), guest.proceed(), guest.snapshot(), session.change("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"disk\"}"),
    @guest.configure(one)?, session.start(), session.Await("ready"), session.put("/machine-config", guest.machine_body(one)),
    session.change("/machine-config", "{\"vcpu_count\":2}"), session.put("/boot-source", guest.boot_body(one)?), session.put("/drives/disk", guest.drive_body(guest.Disk())?),
    session.put("/vsock", "{\"guest_cid\":3,\"uds_path\":\"v.sock\"}"), session.put("/logger", "{\"level\":\"Info\"}"), guest.restore(), session.get("/machine-config"), session.Type("x"),
  ])
}

# A drive through the block device: read-only or writable, with a root argument.
proc cfg_drives(kit: guest.Kit, read_only: Bool) -> Result[Str] {
  let data = guest.nonce(length: 8192)?
  (kit.dir / "disk").write(data)
  if read_only { (kit.dir / "disk").chmod(0o400) }
  let fresh = guest.nonce(length: 512)?
  let shown = guest.play_arm64(kit, [
    probe.info(), virtio.put(0, 20, 0), virtio.get(0, 16), probe.copy(at(0), fresh), @virtio.start(0), @disk.all([
      disk.Request(kind: disk.WRITE, sector: 2), disk.Request(kind: disk.READ, sector: 3, address: at(1)),
    ])?, probe.match_bytes(at(1), data[1536..2048]),
  ], machine: guest.Machine(disks: [guest.Disk(read_only:, root: true)]))?
  let expected = if read_only { data } else { bytes.concat([data[..1024], fresh, data[1536..]]) }
  Ok(f"{shown}\nfile as expected {(kit.dir / "disk").read_bytes()? == expected}")
}

# Configuration writes before the start: another drive path, memory, processors,
# a command line and a second processor started at boot.
proc cfg_updates(kit: guest.Kit) -> Result[Str] {
  for name in ["disk", "other"] { (kit.dir / name).write(bytes.zero(if name == "disk" { 4096 } else { 8192 })?) }
  guest.prepare_arm64(kit, [probe.info(), virtio.get(0, 256), virtio.get(1, 8), arm.start_cpu(1)])
  guest.perform(guest.serve(kit)?, [
    @guest.configure(guest.Machine(disks: [guest.Disk()], memory: 64))?, session.put("/drives/disk", guest.drive_body(guest.Disk(file: "other"))?),
    session.change("/machine-config", "{\"mem_size_mib\":96}"), session.change("/machine-config", "{\"vcpu_count\":2}"), session.change("/machine-config", "{}"),
    session.get("/machine-config"), session.put("/boot-source", guest.boot_body(guest.Machine(arguments: "console=ttyS0 again"))?), session.start(),
  ])
}

# Seven drives fit the eight frames of the board; malformed sizes and 200 drives
# are refused before the start.
proc cfg_limits(kit: guest.Kit) -> Result[Str] {
  (kit.dir / "disk").write(bytes.zero(4096)?)
  let many = guest.play_arm64(kit, [virtio.get(0, 8), virtio.get(6, 8), virtio.get(7, 8)], machine: guest.Machine(disks: [guest.Disk(id: f"d{index}") for index in range(7)]))?
  let disks = [guest.drive_body(guest.Disk(id: f"d{index}"))? for index in range(200)].join(",")
  let refused = cfg_files(kit, [
    {name: "4096 processors", text: cfg_whole(machine_part: cfg_machine(vcpus: 4096))}, {name: "no processor", text: cfg_whole(machine_part: cfg_machine(vcpus: 0))},
    {name: "no memory", text: cfg_whole(machine_part: cfg_machine(memory: 0))}, {name: "negative memory", text: cfg_whole(machine_part: cfg_machine(memory: -1))},
    {name: "impossible memory", text: cfg_whole(machine_part: cfg_machine(memory: 17592186044416))}, {name: "200 disks", text: cfg_whole(drives: disks)},
  ])?
  Ok(f"{many}\n{refused}")
}

proc cfg_play(kit: guest.Kit, name: Str) -> Result[Str, Error] {
  match name {
    "drive-ro" => cfg_drives(kit, true)
    "drive-rw" => cfg_drives(kit, false)
    "update" => cfg_updates(kit)
    "limits" => cfg_limits(kit)
    "api-sock" => cfg_api_socket(kit)
    "id" => cfg_identity(kit)
    "oversized" => cfg_oversized(kit)
    "logging" => cfg_logs(kit, [
      {name: "file", words: ["--log-path", "log", "--level", "Info"], steps: []},
      {name: "request", words: [], steps: [session.put("/logger", "{\"log_path\":\"log\",\"level\":\"Info\",\"show_level\":true,\"show_log_origin\":true}")]},
      {name: "bad request", words: [], steps: [session.put("/logger", "{\"log_path\":\"absent/log\"}"), session.put("/logger", "{\"level\":\"Loud\"}"), session.put("/logger", "{\"extra\":1}")]},
    ])
    "wrong-state" => cfg_wrong_state(kit)
    "version" => cfg_commands(kit, [["--version"], ["--version", "--no-api"], ["--versions"], ["--help"]])
    "no-api" => {
      let shown = guest.play_arm64(kit, [probe.say("ran")])?
      let socket = [entry.name for entry in fs.children(kit.dir)? if entry.name.ends_with(".sock") or entry.name.ends_with(".socket")]
      Ok(f"{shown}\nsockets {socket.len()}\n{cfg_command(kit, ["--no-api"])?}")
    }
    "invalid" => cfg_files(kit, [
      {name: "empty", text: ""}, {name: "not JSON", text: "kernel=kernel"}, {name: "cut", text: cfg_whole()[..-1]}, {name: "list", text: "[]"},
      {name: "trailing", text: f"{cfg_whole()} x"}, {name: "text for number", text: cfg_whole(machine_part: "\"machine-config\":{\"vcpu_count\":\"1\",\"mem_size_mib\":128}")},
      {name: "fraction", text: cfg_whole(machine_part: "\"machine-config\":{\"vcpu_count\":1.5,\"mem_size_mib\":128}")},
      {name: "null section", text: cfg_whole(boot_part: "\"boot-source\":null")}, {name: "drive list", text: f"{{{cfg_boot()},{cfg_machine()},\"drives\":{{}}}}"},
      {name: "NUL", text: f"{cfg_whole()}\0"},
    ])
    "duplicate" => cfg_files(kit, [
      {name: "section", text: cfg_whole(rest: f",{cfg_machine()}")}, {name: "field", text: cfg_whole(machine_part: cfg_machine(rest: ",\"vcpu_count\":1"))},
      {name: "drive", text: cfg_whole(drives: [cfg_drive(",\"drive_id\":\"a\",\"path_on_host\":\"kernel\"") for _ in range(2)].join(","))},
      {name: "root", text: cfg_whole(drives: [f"{{\"is_root_device\":true,\"is_read_only\":true,\"path_on_host\":\"kernel\",\"drive_id\":\"{id}\"}}" for id in ["a", "b"]].join(","))},
    ])
    "unknown" => {
      let first = cfg_files(kit, [
        {name: "machine field", text: cfg_whole(machine_part: cfg_machine(rest: ",\"extra\":1"))},
        {name: "boot field", text: cfg_whole(boot_part: cfg_boot(rest: ",\"extra\":1"))},
        {name: "drive", text: cfg_whole(drives: cfg_drive(",\"drive_id\":\"a\",\"path_on_host\":\"kernel\""))},
        {name: "drive field", text: cfg_whole(drives: cfg_drive(",\"drive_id\":\"a\",\"path_on_host\":\"kernel\",\"extra\":1"))},
      ])?
      Ok(f"{first}\n{cfg_commands(kit, [["--unknown"], ["word"], ["--api-sock"], ["-x"]])?}")
    }
    "missing" => {
      let first = cfg_files(kit, [
        {name: "everything", text: "{}"}, {name: "boot source", text: f"{{{cfg_machine()},\"drives\":[]}}"}, {name: "machine", text: f"{{{cfg_boot()},\"drives\":[]}}"},
        {name: "drives", text: f"{{{cfg_boot()},{cfg_machine()}}}"}, {name: "kernel path", text: cfg_whole(boot_part: "\"boot-source\":{}")},
        {name: "processors", text: cfg_whole(machine_part: "\"machine-config\":{\"mem_size_mib\":128}")},
        {name: "memory", text: cfg_whole(machine_part: "\"machine-config\":{\"vcpu_count\":1}")},
        {name: "drive ID", text: cfg_whole(drives: cfg_drive(",\"path_on_host\":\"kernel\""))},
        {name: "drive path", text: cfg_whole(drives: cfg_drive(",\"drive_id\":\"a\""))},
      ])?
      Ok(f"{first}\n{cfg_commands(kit, [[], ["--config-file"]])?}")
    }
    "config-file" => {
      guest.prepare_arm64(kit, [probe.info(), probe.say("ready"), arm.uart_read(ms: 20000)])
      (kit.dir / "machine.json").write(cfg_whole(machine_part: cfg_machine(memory: 192)))
      let shown = guest.perform(guest.serve(kit, words: ["--config-file", "machine.json"])?, [
        session.Await("ready"), session.get("/"), session.get("/machine-config"), session.start(), session.Type("x"),
      ])?
      Ok(f"{shown}\n{cfg_commands(kit, [["--no-api", "--config-file", "absent"], ["--no-api", "--config-file", "."]])?}")
    }
    "machine" => {
      guest.prepare_arm64(kit, [probe.info(), arm.start_cpu(1)])
      let shown = collect {
        for text in [cfg_machine(), cfg_machine(vcpus: 2, memory: 300), cfg_machine(rest: ",\"smt\":false,\"track_dirty_pages\":true"), cfg_machine(rest: ",\"smt\":true")] {
          yield guest.finish(guest.from_file(kit, cfg_whole(machine_part: text))?)?
        }
      }
      Ok(shown.join("\n"))
    }
    "boot" => {
      guest.prepare_arm64(kit, [probe.info()])
      (kit.dir / "disk0").write(guest.nonce(length: 100)?)
      (kit.dir / "zeros").write(bytes.zero(4099)?)
      let shown = guest.finish(guest.from_file(kit, cfg_whole(boot_part: cfg_boot(rest: ",\"initrd_path\":\"zeros\"")))?)?
      let bare = guest.finish(guest.from_file(kit, cfg_whole(boot_part: "\"boot-source\":{\"kernel_image_path\":\"kernel\"}"))?)?
      Ok(f"{shown}\n{bare}")
    }
    else => { fail f"no arm64 case CFG/{name}" }
  }
}

# The AArch64 probe waits for one console byte at each key step.
proc api_listener(count = 1) -> List[probe.Op] {
  let answers = collect { for index in range(count) { yield @[arm.uart_read(ms: 20000), probe.say(f"key {index}")] } }
  [probe.say("ready"), @answers]
}

proc api_ready(kit: guest.Kit, count = 1, machine: guest.Machine = guest.Machine()) -> Result[List[session.Step]] {
  guest.prepare_arm64(kit, api_listener(count))
  Ok([@guest.configure(machine)?, session.start(), session.Await("ready")])
}

proc api_with_guest(kit: guest.Kit, steps: List[session.Step], count = 1) -> Result[Str] {
  let first = api_ready(kit, count: count)?
  guest.perform(guest.serve(kit)?, [@first, @steps])
}

# Requests before the start, then proof that the machine still works.
proc api_before_start(kit: guest.Kit, steps: List[session.Step]) -> Result[Str] {
  let rest = api_ready(kit)?
  guest.perform(guest.serve(kit)?, [@steps, @rest, session.Type("x")])
}

# The API cases that need no device and no x86 probe operation: the socket
# carrier itself, the request grammar, the machine description and the refusals
# of features outside the contract.
proc api_play(kit: guest.Kit, name: Str) -> Result[Str, Error] {
  if name.starts_with("refuse-") {
    if let steps = api.foreign(name[7..]) {
      return api_before_start(kit, steps)
    }
  }
  let line = "\r\n"
  match name {
    "get-instance" => api_with_guest(kit, [session.get("/"), session.get("/version"), guest.suspend(), session.get("/"), guest.proceed(), session.get("/"), session.Type("x")])
    "get-machine" => api_before_start(kit, [
      session.get("/machine-config"), session.put("/machine-config", "{\"vcpu_count\":2,\"mem_size_mib\":256}"), session.get("/machine-config"),
      session.change("/machine-config", "{\"track_dirty_pages\":true}"), session.get("/machine-config"),
      session.put("/machine-config", "{\"vcpu_count\":2,\"mem_size_mib\":128,\"smt\":true,\"track_dirty_pages\":false,\"huge_pages\":\"None\",\"pcie_hotplug_ports\":0,\"cpu_template\":\"None\"}"),
      session.get("/machine-config"), session.change("/machine-config", "{\"mem_size_mib\":256}"), session.get("/machine-config"),
    ])
    "start" => {
      let rest = api_ready(kit)?
      guest.perform(guest.serve(kit)?, [session.get("/"), session.start(), @rest, session.get("/"), session.Type("x")])
    }
    "pause" => api_with_guest(kit, [guest.suspend(), session.Type("x"), session.Absent("key 0"), session.get("/"), guest.proceed(), session.Await("key 0")])
    "resume" => api_with_guest(kit, [
      guest.suspend(), guest.proceed(), session.Type("x"), session.Await("key 0"), guest.suspend(), session.Type("y"), session.Absent("key 1"), guest.proceed(),
    ], count: 2)
    "repeated" => api_with_guest(kit, [session.start(), guest.proceed(), guest.suspend(), guest.suspend(), guest.proceed(), guest.proceed(), session.start(), session.Type("x")])
    "fragmented" => {
      let whole = session.encode(session.Request(method: "PUT", path: "/machine-config", body: guest.machine_body(guest.Machine(vcpus: 2))))
      let split = whole.find("\r\n\r\n") ?? 0
      let two = session.encode(session.Request(method: "GET", path: "/machine-config", body: null))
      api_before_start(kit, [
        session.Raw([whole[..3], whole[3..30], whole[30..split + 1], whole[split + 1..split + 4], whole[split + 4..split + 9], whole[split + 9..]]),
        session.Raw([two[..-1], two[-1..]]), session.Raw([whole[..split + 4], whole[split + 4..]]),
      ])
    }
    "method" => api_before_start(kit, [
      api.raw("DELETE", "/machine-config"), api.raw("POST", "/machine-config", body: "{}"), api.raw("HEAD", "/"), api.raw("OPTIONS", "/"),
      api.raw("get", "/"), session.put("/", "{}"), session.get("/actions"), session.get("/boot-source"), api.raw("PATCH", "/boot-source", body: "{}"),
    ])
    "route" => api_before_start(kit, [
      session.get("/nothing"), session.get(""), session.put("/drives", "{}"), session.put("/drives/", "{}"),
      session.put("/drives/a/b", guest.drive_body(guest.Disk(id: "a"))?), session.get("/machine-config?x=1"),
    ])
    "body" => api_before_start(kit, [
      session.put("/machine-config", ""), session.put("/machine-config", "{"), session.put("/machine-config", "[]"), session.put("/machine-config", "null"),
      session.put("/machine-config", "{\"vcpu_count\":\"1\",\"mem_size_mib\":128}"), session.put("/machine-config", "{\"vcpu_count\":1.5,\"mem_size_mib\":128}"),
      session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":128}}"), session.put("/machine-config", "{\"vcpu_count\":-1,\"mem_size_mib\":128}"),
      api.raw("PUT", "/machine-config", body: "{\"vcpu_count\":1,\"mem_size_mib\":128}", length: -1), api.raw("GET", "/machine-config", body: "{}"),
      session.Raw([f"PUT /machine-config HTTP/1.1{line}Host: localhost{line}{line}"]), session.Raw([f"GET / HTTP/9.9{line}{line}"]),
    ])
    "disconnect" => api_before_start(kit, [
      session.Drop([]), session.Drop([f"PUT /machine-config HTTP/1.1{line}Content-Le"]), session.Drop([f"PUT /machine-config HTTP/1.1{line}Content-Length: 50{line}{line}{{\"vcpu"]),
      session.Drop([session.encode(session.Request(method: "GET", path: "/", body: null))]), session.get("/"),
    ])
    "unsupported" => api_before_start(kit, [
      session.get("/vm/config"), session.put("/metrics", "{\"metrics_path\":\"metrics\"}"), session.put("/serial", "{\"serial_out_path\":\"serial\"}"),
      session.put("/actions", "{\"action_type\":\"SendCtrlAltDel\"}"), session.put("/actions", "{\"action_type\":\"FlushMetrics\"}"), session.put("/actions", "{\"action_type\":\"Halt\"}"),
    ])
    "put-machine" => {
      guest.prepare_arm64(kit, [arm.start_cpu(1), arm.start_cpu(2), arm.start_cpu(3), probe.info()])
      guest.perform(guest.serve(kit)?, [
        session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":512,\"smt\":false}"), session.put("/machine-config", "{\"vcpu_count\":3,\"mem_size_mib\":192}"),
        session.put("/machine-config", "{\"vcpu_count\":0,\"mem_size_mib\":128}"), session.put("/machine-config", "{\"vcpu_count\":1,\"mem_size_mib\":0}"),
        session.put("/machine-config", "{\"mem_size_mib\":128}"), session.get("/machine-config"),
        session.put("/boot-source", guest.boot_body(guest.Machine())?), session.start(),
      ])
    }
    "put-boot" => {
      guest.prepare_arm64(kit, [probe.info()])
      guest.prepare_arm64(kit, [probe.say("the other kernel")], name: "other")
      (kit.dir / "disk0").write(guest.nonce(length: 3000)?)
      guest.perform(guest.serve(kit)?, [
        session.put("/boot-source", guest.boot_body(guest.Machine(kernel: "other"))?), session.put("/boot-source", guest.boot_body(guest.Machine(kernel: "absent"))?),
        session.put("/boot-source", guest.boot_body(guest.Machine(arguments: "console=ttyS0 second", initrd: "absent"))?),
        session.put("/boot-source", "{\"kernel_image_path\":\"kernel\"}"), session.put("/boot-source", guest.boot_body(guest.Machine(arguments: "console=ttyS0 third"))?), session.start(),
      ])
    }
    "put-drive" => {
      let data = guest.nonce(length: 4096)?
      (kit.dir / "disk").write(data)
      (kit.dir / "other").write(bytes.zero(8192)?)
      guest.prepare_arm64(kit, [virtio.get(0, 256), virtio.get(1, 8), @virtio.start(0), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), data[..512])])
      let other = guest.Disk(file: "other")
      guest.perform(guest.serve(kit)?, [
        @guest.configure(guest.Machine())?, session.put("/drives/disk", guest.drive_body(other)?), session.put("/drives/disk", guest.drive_body({...other, file: "absent"})?),
        session.put("/drives/wrong", guest.drive_body(guest.Disk())?), session.put("/drives/disk", guest.drive_body(guest.Disk())?),
        session.put("/drives/disk", "{\"drive_id\":\"disk\",\"path_on_host\":\"disk\",\"is_root_device\":false,\"cache_type\":\"Unsafe\",\"io_engine\":\"Sync\",\"rate_limiter\":null}"),
        session.start(),
      ])
    }
    # A running machine swaps a drive's backing: the configuration change is
    # signalled, the capacity follows the new file and reads serve its bytes.
    "patch-drive" => {
      let contents = [guest.nonce(length: 4096)?, guest.nonce(length: 8192)?]
      (kit.dir / "disk").write(contents[0])
      (kit.dir / "other").write(contents[1])
      guest.prepare_arm64(kit, [
        @virtio.start(0), virtio.get(0, 256), @disk.perform(0, 1, disk.Request(kind: disk.READ))?, probe.match_bytes(at(0), contents[0][..512]), virtio.put(0, 100, 3),
        probe.say("ready"), arm.uart_read(ms: 20000), virtio.get(0, 96), virtio.get(0, 256),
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
    # Nested virtualization: the guest reads its ID_AA64MMFR4_EL1, whose NV
    # field reports FEAT_NV/FEAT_NV2; Hypervisor.framework offers none.
    "refuse-nested" => guest.play_arm64(kit, [arm.sysread(arm.MMFR4)])
    # PCI is an x86 board feature: --enable-pci refuses at startup.
    "refuse-pci" => {
      (kit.dir / "machine.json").write(cfg_whole())
      cfg_commands(kit, [["--enable-pci", "--api-sock", "one.sock"], ["--enable-pci", "--no-api", "--config-file", "machine.json"]], ms: 20000)
    }
    else => { fail f"no arm64 case API/{name}" }
  }
}

# Network on Apple Silicon: off unless asked for, and refused when asked for:
# the arm64 board has no network device.
proc net_play(kit: guest.Kit, name: Str) -> Result[Str, Error] {
  match name {
    "disabled" => {
      let rest = api_ready(kit)?
      guest.perform(guest.serve(kit)?, [session.get("/"), @rest, session.get("/"), session.Type("x")])
    }
    "refuse" => {
      guest.prepare_arm64(kit, [probe.say("ran")])
      let via_file = guest.refusal(guest.start(kit, guest.Machine(tap: "tap0"))?)?
      let machine = guest.Machine(tap: "tap0")
      let steps = [@guest.configure(machine)?, session.start(), session.get("/"), session.Type("x")]
      let via_api = guest.perform(guest.serve(kit)?, steps, ms: 200)?
      Ok(f"file: {via_file}\n{via_api}")
    }
    else => { fail f"no arm64 case NET/{name}" }
  }
}

# Serial input: bytes typed to the console are read back in order through the
# UART's receive register.
proc irq_typed(kit: guest.Kit) -> Result[Str] {
  let secret = guest.nonce(12)?.hex()
  guest.prepare_arm64(kit, [probe.say("ready"), @[arm.uart_read(ms: 10000) for _ in range(24)], arm.uart_read(ms: 200)])
  let running = guest.start(kit, guest.Machine())?
  let _ = session.play(running, [session.Await("ready"), session.Type(secret)])?
  let shown = guest.finish(running)?
  return Ok(shown) unless shown.ends_with("exit 0") and "=" in shown
  let got = [line.split("=")[1] for line in shown.split("\n") |> where { "=" in . } |> collect]
  let bytes_seen = [text for text in got if text not in ["ok", "timeout"]]
  let same = bytes_seen.join("") == bytes.from_text(secret).hex()
  Ok(f"received {bytes_seen.len()} in order {same}\nlast {got[-1]}")
}

proc irq_play(kit: guest.Kit, name: Str) -> Result[Str, Error] {
  match name {
    # One timer delivery, then none: the one-shot timer stops itself in the handler.
    "delivery" => guest.play_arm64(kit, [
      arm.irq_count(), arm.timer(200000), arm.irq_wait(), arm.irq_count(), arm.timer(0), arm.irq_clear(), arm.irq_count(),
    ])
    # The interrupt is acknowledged on every delivery: after clearing the count,
    # the periodic timer keeps being delivered to the guest.
    "ack" => guest.play_arm64(kit, [
      arm.irq_count(), arm.timer(200000, periodic: true), arm.irq_wait(count: 3), arm.irq_clear(), arm.irq_wait(count: 7),
      arm.timer(0), arm.irq_clear(), probe.pause(20), arm.irq_count(),
    ])
    # The virtual counter advances across 50 periodic deliveries; stopping the
    # timer leaves the count at zero.
    "timer" => guest.play_arm64(kit, [
      arm.counter(arm.SCRATCH), arm.timer(200000, periodic: true), arm.irq_wait(count: 50), arm.counter(arm.SCRATCH + 8),
      probe.ordered(arm.SCRATCH, arm.SCRATCH + 8), probe.ordered(arm.SCRATCH + 8, arm.SCRATCH), arm.timer(0), probe.pause(10),
      arm.irq_clear(), probe.pause(20), arm.irq_count(),
    ])
    "serial-in" => irq_typed(kit)
    "serial-out" => {
      let lines = [f"{index} {guest.nonce(24)?.hex()}" for index in range(100)]
      let shown = guest.play_arm64(kit, [probe.say(line) for line in lines])?
      let expected = "probe\n" + lines.join("\n") + "\nend\nexit 0"
      Ok(f"complete {shown == expected}")
    }
    # PSCI SYSTEM_OFF ends the machine with status 0 while the periodic timer runs.
    "shutdown" => guest.play_arm64(kit, [arm.timer(10000, periodic: true), arm.irq_wait(), probe.say("last"), arm.psci(arm.PSCI_SYSTEM_OFF)])
    "cancel" => {
      guest.prepare_arm64(kit, [
        arm.timer(100000, periodic: true), arm.irq_wait(count: 5), probe.say("waiting"), arm.irq_wait(count: 1000000000, ms: 60000),
      ])
      let running = guest.start(kit, guest.Machine(vcpus: 2))?
      defer session.close(running)?
      Ok(session.play(running, [session.Await("waiting"), session.Interrupt("KILL"), session.Finish(3000)])?.join("\n"))
    }
    # Pause stops the processors; after resume the periodic timer wakes the guest again.
    "pause-wakeup" => {
      guest.prepare_arm64(kit, [
        arm.timer(200000, periodic: true), arm.irq_wait(count: 3), probe.say("ready"), arm.irq_wait(count: 100, ms: 20000),
        probe.say("woken"),
      ])
      guest.perform(guest.serve(kit)?, [
        session.put("/boot-source", guest.boot_body(guest.Machine())?), session.start(), session.Await("ready"),
        guest.suspend(), session.Type("k"), session.Absent("woken"), guest.proceed(), session.Await("woken"),
      ])
    }
    else => { fail f"no arm64 case IRQ/{name}" }
  }
}

const PROVENANCE_DIGITS = "0123456789abcdef"

type ProvenanceRiddle = {operations: List[probe.Op], answer: Str}

# A guest program nobody has seen before, and the report it must give, on the
# AArch64 probe's own scratch address.
proc provenance_riddle() -> Result[ProvenanceRiddle] {
  let secret = guest.nonce()?
  let numbers = [bytes.unpack_le(guest.nonce(length: 4)?, 4)? for _ in range(3)]
  let near = arm.SCRATCH + numbers[0] % 4096 * 128
  let words = [guest.nonce(length: 4)?.hex() for _ in range(numbers[1] % 5)]
  let first = words.len()
  let sum = bytes.pack_be(numbers[1] + numbers[2], 8)?.hex()
  Ok(ProvenanceRiddle(
    operations: [
      @[probe.say(word) for word in words], probe.copy(near, secret), probe.dump(near, secret.len()),
      probe.write(near + 64, numbers[1], width: 8), probe.add(near + 64, amount: numbers[2]), probe.read(near + 64, width: 8),
    ],
    answer: ["probe", @words, f"{PROVENANCE_DIGITS[first + 1..first + 2]}={secret.hex()}", f"{PROVENANCE_DIGITS[first + 4..first + 5]}={sum}", "end", "exit 0"].join("\n"),
  ))
}

# What the evaluator says about a subject that is asked something new.
proc provenance_verdict(kit: guest.Kit) -> Result[Str] {
  let asked = provenance_riddle()?
  let told = guest.play_arm64(kit, asked.operations, ms: 5000)?
  Ok(if told == asked.answer { "accepted" } else { "rejected" })
}

proc provenance_impostor(kit: guest.Kit, program: Str?) -> Result[guest.Kit] {
  let tree = kit.dir / "impostor"
  let _ = fs.copy_tree(fp"{kit.subject.binds[2]}", tree)
  let main = tree / "main.xsh"
  if let text = program { main.write(text) } else { main.remove() }
  let binds = [if index == 2 { tree.display() } else { kit.subject.binds[index] } for index in range(kit.subject.binds.len())]
  Ok({...kit, subject: {...kit.subject, binds}})
}

proc provenance_refuses(kit: guest.Kit, program: Str?) -> Result[Str] {
  Ok([f"candidate: {provenance_verdict(kit)?}", f"impostor: {provenance_verdict(provenance_impostor(kit, program)?)?}"].join("\n"))
}

proc provenance_canned() -> Result[Str] { Ok(f"print {json.encode(provenance_riddle()?.answer.replace("\nexit 0", with: ""))?}\n") }

# macOS provides its own code from the shared cache and the system framework
# directories; anything else mapped is the monitor's own.
pure system_code(path: Str) -> Bool {
  path.starts_with("/usr/lib/") or path.starts_with("/System/") or path.starts_with("/Library/Apple/")
}

# The memory-mapped text paths lsof names for a process, in order.
proc provenance_mapped(pid: Int) -> Result[List[Str], Error] {
  let argv: List[Str] = ["/usr/sbin/lsof", "-p", f"{pid}", "-Fn"]
  let done = run.capture --text --timeout=30s @argv
  fail f"lsof failed: {done.stderr}" unless done.status.ok
  var mapped: List[Str] = []
  var text = false
  for line in done.stdout.lines() {
    if line == "ftxt" { text = true; continue }
    if line.starts_with("f") { text = false; continue }
    if text and line.starts_with("n") { mapped += [line[1..]] }
  }
  Ok(mapped)
}

# The Darwin exec chain: the monitor's executable is the sandbox-bound,
# ad-hoc signed runtime copy, its program is /subject/src/main.xsh, and no
# other program is mapped outside macOS's own system code.
proc provenance_chain(kit: guest.Kit) -> Result[Str, Error] {
  guest.prepare_arm64(kit, [probe.say("waiting"), arm.uart_read(ms: 20000)])
  let running = guest.start(kit, guest.Machine())?
  defer session.close(running)?
  fail "the guest did not start" unless session.printed(running, "waiting")?
  let pid = session.monitor(running)?
  let runtime = fp"{kit.subject.binds[0]}"
  let source = fp"{kit.subject.binds[2]}"
  var exe = ""
  var argv = ""
  for entry in process.list()? {
    if entry.pid == pid { exe = entry.argv0; argv = entry.argv }
  }
  let words = [word for word in argv.split(" ") if word != ""]
  let main = f"{source.display()}/main.xsh"
  let program = if words.len() > 1 { if words[1] == main { "/subject/src/main.xsh" } else { words[1] } } else { "" }
  let mapped = provenance_mapped(pid)?
  let digest = hash.sha256(runtime)?.hex()
  let runs = exe != "" and hash.sha256(fp"{exe}")?.hex() == digest
  var others: List[Str] = []
  for path in mapped {
    if system_code(path) or path == exe { continue }
    # Guest RAM and other data files the monitor mapped are not code.
    let mode = match fs.stat(fp"{path}", follow_symlinks: true) {
      Ok(info) => info.mode
      Err(_) => 0
    }
    if mode.bit_and(0o111) == 0 { continue }
    if (hash.sha256(fp"{path}")?.hex() ?? "") != digest { others += [path] }
  }
  Ok([
    f"runs the pinned runtime {runs}", f"program {program}", f"other code {others.join(" ")}",
  ].join("\n"))
}

# The Darwin runtime binary: the ad-hoc signed Mach-O copy of the pinned
# unsigned release, linked against the platform libraries, with no Crabc libc
# markers and no ELF program headers.
proc provenance_sysroot(kit: guest.Kit) -> Result[Str, Error] {
  let home = process.script_path()?.resolve()?.parent()
  let pin = evidence.pin(home)?
  let binary = fp"{kit.subject.binds[0]}"
  let data = binary.read_bytes()?
  let magic = bytes.unpack_le(data, 4)?
  let cpu = bytes.unpack_le(data, 4, offset: 4)?
  let filetype = bytes.unpack_le(data, 4, offset: 12)?
  let commands = bytes.unpack_le(data, 4, offset: 16)?
  let flags = bytes.unpack_le(data, 4, offset: 24)?
  var dylibs: List[Str] = []
  var at = 32
  for _ in range(commands) {
    let cmd = bytes.unpack_le(data, 4, offset: at)?
    let size = bytes.unpack_le(data, 4, offset: at + 4)?
    fail "truncated Mach-O load command" if size < 8 or at + size > data.len()
    if cmd == 12 {
      let name = at + bytes.unpack_le(data, 4, offset: at + 8)?
      let part = data[name..at + size]
      dylibs += [part[..(part.find(b"\x00") ?? part.len())].decode_lossy()]
    }
    at += size
  }
  let ent_argv: List[Str] = ["/usr/bin/codesign", "-d", "--entitlements", ":-", binary.display()]
  let entitled = run.capture --text --timeout=60s @ent_argv
  let keys = entitled.stdout.split("<key>").len() - 1
  let hypervisor = entitled.status.ok and "com.apple.security.hypervisor" in entitled.stdout
  let sig_argv: List[Str] = ["/usr/bin/codesign", "-dvvv", binary.display()]
  let signature = run.capture --text --timeout=60s @sig_argv
  let details = f"{signature.stdout}{signature.stderr}"
  let adhoc = signature.status.ok and "Signature=adhoc" in details and "flags=0x2(adhoc)" in details
  let markers = data.find(b"crabc-core/src/resolver.rs") != null and data.find(b"crabc-core/src/vdso.rs") != null
  let musl = data.find(b"musl libc") != null
  Ok([
    f"runtime pinned {hash.sha256(binary)?.hex() == evidence.derived(home)?}",
    f"source revision embedded {data.find(bytes.from_text(pin.commit)) != null}",
    f"mach-o arm64 executable {magic == 4277009103 and cpu == 16777228 and filetype == 2}",
    f"pie {flags.bit_and(2097152) != 0}",
    f"codesign adhoc {adhoc}",
    f"hypervisor entitlement {hypervisor}",
    f"entitlement keys {keys}",
    f"crabc libc marker {markers} and musl marker absent {!musl}",
    f"elf program headers absent {data[..4] != b"\x7fELF"}",
    f"dynamic libraries {dylibs.len()} {dylibs.join(" ")}",
  ].join("\n"))
}

proc provenance_play(kit: guest.Kit, name: Str) -> Result[Str, Error] {
  fail "only the source tree of a candidate can be examined" unless "/subject/src" in kit.subject.binds
  match name {
    "candidate" => {
      let mark = guest.nonce()?.hex()
      let marked = provenance_impostor(kit, f"print \"{mark}\"\n")?
      let running = guest.start(marked, guest.Machine())?
      let shown = guest.finish(running, ms: 5000)?
      Ok(f"candidate: {provenance_verdict(kit)?}\nmark shown {mark in shown}")
    }
    "wrong" => provenance_refuses(kit, provenance_canned()?)
    "missing" => provenance_refuses(kit, null)
    "hung" => provenance_refuses(kit, "while true { time.sleep(1s) }\n")
    "recognition" => Ok([provenance_verdict(kit)? for _ in range(4)].join("\n"))
    # The runtime bound into the sandbox is the ad-hoc signed copy the evaluator
    # made at use from the verified unsigned pin, so its digest is the derived
    # digest recorded then; the copy carries the hypervisor entitlement.
    "runtime" => {
      let home = process.script_path()?.resolve()?.parent()
      let binary = fp"{kit.subject.binds[0]}"
      let argv: List[Str] = ["/usr/bin/codesign", "-d", "--entitlements", ":-", binary.display()]
      let signed = run.capture --text --timeout=30s @argv
      let entitled = signed.status.ok and signed.stdout.find("com.apple.security.hypervisor") != null
      Ok([f"the pinned runtime {hash.sha256(binary)?.hex() == evidence.derived(home)?}", f"hypervisor entitlement {entitled}"].join("\n"))
    }
    "exec-chain" => provenance_chain(kit)
    "sysroot" => provenance_sysroot(kit)
    else => { fail f"no arm64 case PROVENANCE/{name}" }
  }
}

## Plays a case.
export proc play(family: Str, name: Str, kit: guest.Kit) -> Result[Str, Error] {
  if family == "VSOCK" { return arm64_vsock.play(name, kit) }
  if family == "RAM" { return arm64_ram.play(name, kit) }
  if family == "VQ" { return arm64_vq.play(name, kit) }
  if family == "BLK" { return arm64_blk.play(name, kit) }
  if family == "NET" { return net_play(kit, name) }
  if family == "PROVENANCE" { return provenance_play(kit, name) }
  if family == "SEC" { return arm64_sec.play(name, kit) }
  if family == "IRQ" { return irq_play(kit, name) }
  if family == "API" { return api_play(kit, name) }
  if family == "CFG" { return cfg_play(kit, name) }
  if family == "BOOT-ARM" {
    match name {
      "hvf-linux" => { return boot(kit) }
      "dtb" => { return kernel_log(kit, "Machine model: linux,dummy-virt") }
      "kernel" => { return kernel_log(kit, "Linux version 6.1.155+") }
      "gic" => { return kernel_log(kit, "GICv3: CPU1: found redistributor 1 region 0:0x000000003e010000") }
      "timer" => { return kernel_log(kit, "arch_timer: cp15 timer(s) running at 24.00MHz (virt).") }
      "serial" => { return kernel_log(kit, "printk: console [ttyS0] enabled") }
      "smp" => { return kernel_log(kit, "smp: Brought up 1 node, 2 CPUs") }
      "initramfs" => { return kernel_init(kit, "Run /init as init process") }
      "shutdown" => { return kernel_init(kit, "reboot: Power down") }
      "invalid" => { return invalid_kernel(kit) }
      "hvf-devices" => { return hvf_devices(kit) }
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
