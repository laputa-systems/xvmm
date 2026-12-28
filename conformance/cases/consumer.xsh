##! Laputa's own harness, unchanged, with the monitor under test in the place of
##! its Firecracker binary. laputa.xsh builds the root directory it runs in.

use guest
use session
use laputa_result

# What decides a case: tests of the pinned Laputa, by the backend they run with.
# Laputa has fewer tests than there are cases, so some decide two.
type Trial = {backend: Str, tests: List[Str], witness: laputa_result.Witness = laputa_result.Harness}

const JOURNAL = "tests/system/trust_guest.xsh::trust_guest_power_cut_at_every_journal_fsync_recovers_forward"
const ISOLATION = "tests/system/trust_guest.xsh::firecracker_restores_share_no_writable_state_or_identity"
const REUSE = "tests/system/trust_guest.xsh::firecracker_persistent_barrier_is_reused_until_an_input_changes"
const DEATH = "tests/system/firecracker_parent_death.xsh::firecracker_guest_dies_when_harness_is_killed"
const KEYS = [
  "changes_with_the_firecracker_binary", "changes_with_the_kernel", "changes_with_the_initramfs", "changes_with_the_guest_memory",
  "changes_with_the_harness_revision", "changes_with_the_host_cpu_model", "changes_with_the_host_kernel", "changes_with_the_kvm_module_parameters",
]
const COLD = "firecracker"
const RESTORED = "firecracker-restore"

pure trial(name: Str) -> Result[Trial] {
  match name {
    "cold-linux" => Ok(Trial(backend: COLD, tests: [JOURNAL]))
    "linux-trust" => Ok(Trial(backend: RESTORED, tests: [JOURNAL]))
    "linux-barrier" => Ok(Trial(backend: RESTORED, tests: [REUSE]))
    "linux-restore" => Ok(Trial(backend: RESTORED, tests: [ISOLATION], witness: laputa_result.Restore))
    "linux-isolation" => Ok(Trial(backend: RESTORED, tests: [ISOLATION], witness: laputa_result.Isolation))
    "linux-cache" => Ok(Trial(backend: RESTORED, tests: [@[f"tests/system/firecracker_barrier.xsh::barrier_key_{key}" for key in KEYS], REUSE]))
    "linux-cleanup" => Ok(Trial(backend: COLD, tests: [DEATH]))
    else => fail f"no case CONSUMER/{name}"
  }
}

const MONITOR = "/laputa/.out/asterinas-firecracker/bin/firecracker"
const DURATION = rx" [0-9.]+m?s$"
const PATIENCE = 110000
# The harness says that it waits five seconds for the API socket, but it counts
# each try as eleven times its length, so a busy host can make a good monitor
# late. A monitor that is late every time fails.
const LATE = "API socket did not accept connections"
const ATTEMPTS = 3
# The root has no commands but busybox. Runs a program; if it fails or hangs, shows the ends of what its guests and
# monitors said. All they write goes to memory, so that no disk delays them.
const WATCHED = """busybox timeout 100 "$@"
status=$?
if [ "$status" = 0 ]; then
  [ "$0" = watched ] && exit 0
  cd /tmp/xsh-test-*-firecracker_restores_share_no_writable_state_or_identity || exit 1
  if [ "$0" = isolation ]; then
    cd firecracker-isolation-disks-* || exit 1
    different() {
      busybox cmp -s "$1" "$2"
      [ "$?" = 1 ] || { echo "expected distinct readable disks $1 and $2" >&2; exit 1; }
    }
    different run-a.ext4 run-b.ext4
    different base.ext4 run-a.ext4
    different base.ext4 run-b.ext4
    echo "both disks differ from each other and the base"
    exit 0
  fi
  for part in work a b; do
    set -- firecracker-isolation-"$part"-*
    [ "$#" = 1 ] || { echo "ambiguous restore directory for $part" >&2; exit 1; }
    if [ "$part" = work ]; then set -- "$1"/initramfs.cpio.barrier-source-*; fi
    [ "$#" = 1 ] && [ -f "$1/serial.log" ] || { echo "expected one serial log for $part in $*" >&2; exit 1; }
    echo "$part"
    busybox awk '/BARRIER_READY|CUT witness/ {sub(/\r$/, ""); print; found=1} END {if (!found) exit 1}' "$1/serial.log" ||
      { echo "cannot read restore witness from $1/serial.log" >&2; exit 1; }
  done
  exit 0
fi
cd /tmp
busybox find . -type f -size +0 '(' -name serial.log -o -name 'firecracker*.log' -o -name console -o -name log ')' | busybox sort | while read -r name; do
  echo "-- $name"
  busybox tail -n 12 "$name"
done
exit $status"""
const COLD_ASTERINAS = """busybox cp /files/laputa-root.ext2 /tmp/root.ext2
/host/xsh infra/asterinas/run-test-vm.xsh -- "$0" /config.json /tmp/console /tmp/log "" 300 || exit
busybox tr -d '\r' < /tmp/console | busybox grep ^LAPUTA_ASTERINAS_"""
const ASTERINAS = """{"boot-source":{"kernel_image_path":"/files/asterinas.elf","initrd_path":"/files/laputa-initramfs.cpio.gz","boot_args":"console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init"},"drives":[{"drive_id":"laputa-root","path_on_host":"/tmp/root.ext2","is_root_device":true,"is_read_only":false}],"machine-config":{"vcpu_count":2,"mem_size_mib":1024}}"""

# Runs a program in Laputa's root directory and returns its output and status.
proc perform(kit: guest.Kit, backend: Str, words: List[Str], witness: laputa_result.Witness = laputa_result.Harness) -> Result[Str] {
  let mode = match witness { laputa_result.Harness => "watched", laputa_result.Restore => "restore", laputa_result.Isolation => "isolation" }
  let root = kit.dir / "root"
  let monitor = fp"{root}{MONITOR}"
  monitor.parent().mkdir(parents: true)
  monitor.write(f"#!/bin/sh\nXSH_MODULE_PATH={kit.subject.modules} exec {kit.subject.program.join(" ")} \"$@\"\n", mode: 0o755)
  let binds = collect {
    for index in range(kit.subject.binds.len() / 2) { yield @["--ro-bind", kit.subject.binds[2 * index], kit.subject.binds[2 * index + 1]] }
  }
  let variables = [
    "PATH=/host:/usr/bin:/bin:/sbin", "HOME=/tmp", "TMPDIR=/tmp", "XSH_HOST=/host/xsh", "XSH_ROOT=/xsh", "XSH_MODULE_PATH=/laputa:/xsh/core",
    f"LAPUTA_VM_BACKEND={backend}",
  ]
  let running = session.enclosed(kit.dir, [
    "/usr/bin/bwrap", "--unshare-user", "--unshare-pid", "--unshare-ipc", "--unshare-uts", "--unshare-net", "--die-with-parent", "--clearenv",
    "--cap-drop", "ALL", "--bind", root.display(), "/", "--tmpfs", "/tmp", "--dev", "/dev", "--proc", "/proc", "--dev-bind", "/dev/kvm", "/dev/kvm",
    "--ro-bind", "/sys/module", "/sys/module", "--ro-bind", kit.files.display(), "/files", @binds, "--remount-ro", "/",
    "--chdir", "/laputa", "--", "/bin/env", @variables, "/bin/sh", "-c", WATCHED, mode, @words,
  ])?
  defer session.close(running)?
  let status = session.finished(running, PATIENCE)?
  let lines = [@session.console(running)?.lines(), @session.errors(running)?.lines(), if status == null { "still running" } else { f"exit {status ?? 0}" }]
  Ok([DURATION.replace(line, with: "") for line in lines].join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  let root = kit.dir / "root"
  root.mkdir()
  let archive = kit.files / "laputa.tar"
  run tar -C $root -xf $archive
  if name == "cold-asterinas" {
    (root / "config.json").write(ASTERINAS)
    let shown = perform(kit, COLD, ["/bin/sh", "-c", COLD_ASTERINAS, MONITOR])?
    laputa_result.check(shown, [], laputa_result.Harness)
    return Ok(shown)
  }
  let {backend, tests, witness} = trial(name)?
  let selection = collect { for id in tests { yield @["--exact-id", id] } }
  var ending = ""
  for _ in range(ATTEMPTS) {
    ending = perform(kit, backend, ["/host/xsht", "test", "--jobs", "1", "--timeout", "240s", "--keep-temp", @selection], witness:)?
    if LATE not in ending { break }
  }
  laputa_result.check(ending, tests, witness)
  Ok(ending)
}
