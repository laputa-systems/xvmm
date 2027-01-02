# XVM-22 inputs plan: qualify the CTRS guest on KVM and HVF

**Unparked (2027-01-02)**: CTRS main `67658343` supplies both guest kernels — `guest/out/Image` (arm64, with `VIRTIO_MMIO` and `SERIAL_8250`, what Apple Silicon HVF exposes) and `guest/out/vmlinux-x86_64` — and its trial record shows trials passing on XVMM `391380c`. Do not substitute XVMM's fixture kernels. What remains to qualify: correct capacity on a sparse journaled disk, and fresh interrupted-shutdown, restart, ordinary power-off and parent-death witnesses against those kernels on both hosts.

The inputs plan for [XVM-22](../work/tickets/XVM-22.json), written 2027-01-02 from a read-only investigation. All facts below were checked in git objects
(`git -C`, `git show`) and local caches unless marked inferred.

## Pinned inputs

| Input | Exact value | Where it lives |
| --- | --- | --- |
| XVMM | `38cdc77f166cc33cb96ec88c799f2a116e81f126` (main; contains `e8d7950` HVF/vsock PR #3, which ctrs requires; trial used `dead7be`) | `~/repos/laputa-systems/xvmm`; pass its `src/` as `CTRS_XVMM_SOURCE` |
| XSH runtime | `release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` (`conformance/runtime.json`). darwin-arm64 sha256 `4b0022dda40070cdd3f9e253a4f4b6e3fb3fc6b3fce5810c64c8ef569f09108f` (24,577,152 B); x86_64-linux sha256 `f3a93bb7f20b83c7bbf1f38fee2abf1546237dfc807b329f457f4083777a7de6` (32,182,120 B) | sentry: `~/.cache/xvmm/signed-4b0022dda40070cd-ed6ae1ea/xsh` (ad-hoc signed copy; unsigned pin at `runtime-4b0022dda40070cd/xsh`, sha verified). Threadripper: `~/.cache/xvmm/runtime-f3a93bb7f20b83c7/xsh` (per ctrs evidence/roadmap; not on sentry) |
| CTRS | `540eeb261d72f6e2b5a47c3ce775e214c64bf44c` (main 2027-01-01 21:45 -0800). Carries the updated `docs/evidence/xvmm-guest.md`, `tests/xvmm-guest.xsh`, protocol 21, fixes `6f9598d4`, `3b775ec2`, `2521b84f`, `0e115be9`; says "Use XVMM e8d7950 or later" | `~/repos/ctrs` (read-only here; build in a fresh clone at the pin, not the active checkout) |
| CTRS trial engine | `cargo build --locked -p ctrs --features xvmm-trial --target-dir <scratch>/trial` (trial-only; never install) | scratch; sha256 recorded with evidence |
| CTRS guest agent | `ctrs-init` static for the guest arch: x86_64 for KVM, `--target aarch64-unknown-linux-musl` for HVF; packed by `cargo xtask pack-guest INIT arm.cpio` | scratch; digest recorded |
| CTRS kernel source | Linux 7.3.7, sha256 `c4cbb90c12f90d59e49320b9ab0b5e7b7de0c15dd56ede5bc0c81ba16b30e59d` (162,692,888 B), pinned in `sources.lock.json`; 22 patches `guest/kernel/patches/*`, config `guest/kernel/ctrs.config` (556 lines), `guest/kernel/build.sh` | `cargo xtask kernel` on sentry (Docker present) in the pinned clone; fetches to `~/.cache/ctrs-inputs` (empty on sentry today) |
| CTRS kernel artifact | arm64 `Image`: must be rebuilt at 540eeb26. Existing `~/repos/ctrs/guest/out/Image` is Linux 7.3.7, 20,566,024 B, built 2026-11-30, sha256 `af1a3703…`, **stale** (before patches 0024/0025 of 2026-12-05 and the lock of 2026-12-18). x86_64: **no CTRS kernel exists at this revision** (see Risks) | rebuilt into `~/.cache/xvmm/ctrs-xvm22/Image.aarch64` (+ `.config`, sha256) |
| Journaled disk | 16 GiB sparse ext4 **with journal**: `truncate -s 16g worker.ext4`; macOS `"$(brew --prefix e2fsprogs)/sbin/mke2fs" -q -t ext4 -F -b 4096 -m 0 -E lazy_itable_init=1,nodiscard worker.ext4`; Linux `mke2fs … -L ctrs-data`. Check `dumpe2fs -h` shows `has_journal`. Never use `laputa-root.ext2` (`4a8d4e15…`, 512 MiB ext2, no journal; the trial's fixture disk) | `~/.cache/xvmm/ctrs-xvm22/worker.ext4` + sha256; copy per run (reflink/clone) |
| XVMM fixtures (fallback only) | `vmlinux-6.1.155` `e20e46d0…`, `vmlinux-6.1.155.aarch64` `e3544b10…` in `~/.cache/xvmm/files-affc205cd2f0f9d8` (trial used `files-03fa460d1d8c3a1f`) | these are Firecracker CI kernels, **not** a CTRS kernel |

Do not add any of these to `conformance/fixtures.json`: `conformance/lib/evidence.xsh`
derives `files-<hash>` from `conformance/guest` plus `fixtures.json`, so touching
them changes protected evaluator inputs. Keep trial inputs in `~/.cache/xvmm/ctrs-xvm22/`.

## What CTRS expects from XVMM

- **No Firecracker backend.** `crates/ctrs-vmm` has VZ (`apple.rs`, macOS aarch64) and
  `process.rs` (native Linux root agent). `--features xvmm-trial` selects `process.rs`
  on macOS too; there is no runtime VMM selection and no Firecracker API client.
  `Vm::is_supported()` in xvmm-trial requires an unprivileged user (euid != 0).
- **Launch (verified `crates/ctrs-vmm/src/process.rs` 94–112):**
  `xsh <xvmm>/src/main.xsh -- --no-api [--enable-pci on x86_64] --config-file <vm.json>`
  with env `XSH_MODULE_PATH=<xvmm>/src`, `HOME=TMPDIR=<private dir>`, `PATH=/usr/bin:/bin`,
  stdin `/dev/null`, stdout = console fd/file; cwd = private `~/.s/ctrs-agent-<pid>-<n>` dir.
- **Machine config (written by the harness, not ctrs; `tests/xvmm-guest.xsh`):**
  `boot-source {kernel_image_path, initrd_path, boot_args: "console=ttyS0 reboot=k panic=1 rdinit=/init"}`,
  `machine-config {vcpu_count, mem_size_mib}`,
  `drives [{drive_id:"data", path_on_host:<absolute copy>, is_root_device:false, is_read_only:false}]`,
  `vsock {guest_cid:3, uds_path:"v"}`. No network interfaces (trial asserts no `eth0`).
- **vsock (`src/devices/vsock/vsock.xsh`):** host→guest opens UDS `v`, writes
  `CONNECT <port>\n`, expects `OK <port>\n`; guest→host dials bind `<uds_path>_<port>`
  (ctrs uses `v_1024` etc.). Ports: control 1024, copy 1028, exec 1031, DNS 1037,
  relay 1038 (`ctrs-proto`). XVMM caps connections at 16 per device (`MAX_CONNECTIONS`).
- **Exit contract:** ctrs waits 10 s for the monitor after `Msg::Shutdown`, then
  force-stops; xvmm-trial requires exit status 0 (`exited_successfully`), else logs
  "XVMM did not stop cleanly" and the daemon exits nonzero. Boot connect wait is 90 s
  under xvmm-trial. Console goes to `<data>/vm-console.log` (+ `.prev`).
- **Guest kernel expectations:** initramfs with `/init` = static `ctrs-init`
  (`rdinit=/init`), `/dev/console`; first virtio-blk is `/dev/vda` (hard-coded in
  `ctrs-init/src/linux/data_disk.rs`), ext4 mounted at `/var/lib/ctrs`, journaled,
  grown to device size; virtio-vsock; cgroup v2, namespaces, seccomp, overlayfs
  built in; no modules; 4 KiB pages. No host share/virtiofs in the trial.
- **Board fit:** x86 uses `--enable-pci` (ACPI + MCFG + virtio-pci; without PCI the
  trial saw no data disk on 6.1.155). arm64 HVF (source-verified) exposes only
  `virtio-mmio` devices and an `ns16550a` UART; **no PCI and no virtio-console**.
  HVF RAM cap is 1 GiB (`src/boot/arm64/layout.xsh` `RAM_LIMIT`); 1024 MiB works.
- **Host platforms:** KVM = Threadripper x86_64 (admitted); HVF = sentry Apple Silicon.
  HVF is arm64-only: no x86 guest can run there; the HVF matrix row is the aarch64
  equivalent (CTRS arm64 guest), while "ordinary x86 power-off" is KVM-only.

## The P1 witness matrix

Common: run the pinned harness `sh bootstrap/buildlib-tasks tests/xvmm-guest.xsh
ENGINE XVMM RUNTIME KERNEL INITRD DISK [--pci on KVM] [--cpus 2 --memory 1024]` from
the pinned ctrs clone; it writes `vm.json`, sets `CTRS_*`, runs stock Docker against
the private socket, and sends SIGTERM then requires daemon exit 0. Use a fresh disk
copy per run. Record inputs' sha256, `uname -a`, SHAs.

| Witness | What is run | Observable proof | Owner of a defect |
| --- | --- | --- | --- |
| 1. Ordinary power-off | KVM: SIGTERM daemon (after a container writes+syncs a volume), **without** `ctrs.xvmm_reset=1`. Guest agent `sync()` then `reboot(LINUX_REBOOT_CMD_POWER_OFF)`. HVF: same with arm64 kernel (PSCI SYSTEM_OFF) | Monitor exits 0 within 10 s; daemon exits 0; no "did not stop cleanly"; console shows power down; `e2fsck -fn` exits 0 | x86: **XVMM** (`src/boot/x86/tables.xsh` FADT has no PM1a; `src/lifecycle/board.xsh` handles no ACPI PM write). HVF: PSCI path already returns status 0 (`src/platform/hvf/arm64.xsh:376`); CTRS kernel boot blocked on risk 2 |
| 2. Restart | Clean stop, then start a new daemon on the same `data.img`/`data`/`state`; first request boots a fresh VM; read back a named volume and a stopped container | Second boot reaches Hello; `/cache/value` unchanged; `e2fsck -fn` exits 0; both daemon exits 0 | xvmm if monitor/block fails; ctrs if records/disk don't persist |
| 3. Interrupted shutdown | Container writes + `sync`, then SIGKILL daemon/monitor during shutdown (before power-off completes); restart on same disk (ctrs `--worker` Crash phase already does this mid-build) | Next mount replays journal; synced file intact; `e2fsck -fn` exits 0; no orphan monitor; second build matches | ctrs owns disk/journal/harness; XVMM `src/devices/block/block.xsh` owns FLUSH/fsync (kind 4 → `file.sync()`) |
| 4. Parent death | Boot guest, record monitor PID (child of daemon), `kill -KILL <daemon pid>` **only** (not the group), wait ≤10 s, then start a new engine on the same disk | Monitor and its vCPU threads gone; no orphan holding disk/socket; next boot and `e2fsck -fn` clean | **Neither side does this today** (see Risks); likely XVMM lifecycle (`src/main.xsh`, `src/platform/hvf/arm64.xsh`), optionally ctrs-vmm spawn |
| 5. Sparse capacity | 16 GiB sparse journaled ext4; boot; `docker run -v cache:/cache alpine df -B1 /cache`; write a small file; on host `ls -l` vs `du -k data.img`; `dumpe2fs -h` | Guest df total equals `blocks×4096` = 16 GiB; host logical size 17,179,869,184 B while `du` stays small; `has_journal` present; `e2fsck -fn` 0 | XVMM block capacity is `file.size()/512` (`block.xsh:76`, verified); ctrs `grow_data_filesystem` must not mis-size; dedupe = ctrs |

## Evidence to capture

Per host and witness: exact commands; input digests (xvmm, xsh, ctrs engine,
initramfs, kernel, disk, image index digest); daemon exit code; monitor PID and exit
status; console log tail (`vm-console.log`); `e2fsck -fn` exit and output; `dumpe2fs
-h` features/blocks; `du`/`ls -l` of disk; `docker version`/image digest; uname and
CPU/KVM/HVF profile. Keep raw logs next to the trial record; no credentials, no
production disks, scratch under `.work/tmp`, sockets under `~/.s`.

## Risks and open questions

1. **No CTRS x86_64 guest kernel at 540eeb26.** `guest/kernel/ctrs-x86_64.config`
   and the `KARCH=x86_64` build arm were deleted 2026-12-05 in `443af225` (Intel Mac
   removal); the 7.3.7 bzImage was never built. KVM with "a qualified CTRS kernel"
   needs CTRS to restore an x86_64 config/build (the old config is 23 lines: X86_64,
   ACPI, PCI_MMCONFIG, RELOCATABLE, KVM_GUEST, LZ4; add 8250 console; it relies on
   ctrs.config for PCI/VIRTIO_PCI), **or** owner approval to use XVMM's pinned
   `vmlinux-6.1.155` (`e20e46d0…`) as the KVM kernel. Decision needed.
2. **CTRS arm64 kernel lacks virtio-mmio and 8250** (trial record; verified
   `ctrs.config` has `VIRTIO_PCI`/`VIRTIO_CONSOLE`, no `VIRTIO_MMIO`, no `SERIAL_8250`).
   XVMM HVF arm64 exposes only virtio-mmio + ns16550a. CTRS must enable
   `CONFIG_VIRTIO_MMIO` and the 8250/OF console driver (additive; VZ keeps virtio-pci)
   or HVF cannot boot the CTRS kernel. CTRS owns its kernel; another agent owns ctrs.
3. **Ordinary x86 power-off is missing in XVMM.** FADT (`tables.xsh`) has only DSDT/
   flags/version; no PM1a control block, no PIO handler in `board.write_port`. Trial
   proved the guest halts while the monitor stays alive; the workaround
   (`ctrs.xvmm_reset=1` → RESTART → i8042 `0xFE` → `device.Reset` → exit 0) is still
   in ctrs HEAD (`ctrs-init/linux/mod.rs:472`, `tests/xvmm-guest.xsh`). Fix in XV1
   unit owning `src/boot/x86/tables.xsh` + `src/lifecycle/board.xsh` (plan unit
   `integration`/`serial-irq`), then remove the ctrs opt-in.
4. **Parent death is not implemented.** Verified: no PDEATHSIG in the xvmm-trial
   spawn (`crates/ctrs-vmm/src/process.rs`), none in xvmm `src/main.xsh`, and
   `src/platform/hvf/arm64.xsh` polls only API/vCPU/console/device fds. Laputa's own
   Firecracker harness arms it externally (`laputa/system/firecracker.xsh:233`
   `setpriv --pdeathsig KILL`); ctrs's Crash test kills the process group
   ("the scope kills the group"; XSH cancels process groups, `xsh docs/ARCHITECTURE.md:1747`),
   which is not parent death. Linux can use
   `PR_SET_PDEATHSIG` (XSH exposes `linux.set_parent_death_signal`, used by
   `core/setpriv.xsh`); macOS has no prctl, so it needs a parent-PID/kqueue watch or
   a parent-owned pipe. Choose mechanism and owner; both are product changes.
5. **Stale kernel artifact.** Local `guest/out/Image` (`af1a3703…`) is 2026-11-30,
   before patches 0024/0025 and the 7.3.7 lock; rebuild from 540eeb26 with
   `cargo xtask kernel` in a clean clone on sentry (Docker present; needs network for
   the 162 MB tarball into empty `~/.cache/ctrs-inputs`), record new sha256 + config.
   `brew --prefix e2fsprogs` exists on sentry for `mke2fs`/`e2fsck`.
6. **Mutable image tag.** `tests/xvmm-guest.xsh` defaults to `alpine:3.21` (pull
   `--quiet`, tag mutable). Pin a digest or a locally loaded fixture image for the
   trial; recorded index in the old record is `bc214871…`.
7. **Sparse-disk host guard.** Under XVMM there is no `/mnt/mac` virtiofs share, so
   ctrs's host-free-space guard (`data_disk.rs` reserved_clusters) is absent; "sparse
   disk that fills its host" stays unqualified (ctrs roadmap says replace the guard
   first). P1 only asks correct capacity.
8. **vsock connection cap** 16 in XVMM vs ctrs's multiple ports/execs/copies; the
   trial passed, but concurrency stress is untested (XVMM VSOCK unit).
9. **HVF memory cap** exactly 1 GiB: `machine-config.mem_size_mib` > 1024 is refused;
   run with 1024 (or ctrs default overrides via `vm.json`). Raising it is ctrs
   roadmap's separate item.
10. **No evaluator/epoch change.** Do not add case IDs or grade these witnesses: the
    640-case evaluator, controller sequence and signed review stay unchanged; scoring
    consumer cases or adding/refusing cases needs a reviewed epoch. XVM-22 is a trial
    record + tests/docs; cross-repo ctrs changes need ctrs-owner authority.
