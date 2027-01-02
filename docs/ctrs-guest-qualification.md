# XVM-22: qualify the CTRS guest on KVM and HVF

**Qualified (2027-01-02)**: CTRS main `67658343` supplies both guest kernels — `guest/out/Image` (arm64, with `VIRTIO_MMIO` and `SERIAL_8250`, what Apple Silicon HVF exposes) and `guest/out/vmlinux-x86_64` — and the [qualification record](#qualification-record) below passed every witness on XVMM `391380c` on Apple Silicon HVF and Linux x86-64 KVM. Do not substitute XVMM's fixture kernels.

The inputs plan for [XVM-22](../work/tickets/XVM-22.json), written 2027-01-02 from a read-only investigation, and the qualification record of the requalification run that followed. All facts were checked in git objects
(`git -C`, `git show`) and local caches unless marked inferred.

## Pinned inputs

| Input | Exact value | Where it lives |
| --- | --- | --- |
| XVMM | `391380c6d2897b9c09e6b7c2b203c09391baf451` (main; contains `e8d7950` HVF/vsock PR #3, `7386e50`/`4b59ed5` x86 ACPI S5 power-off, `682d042` parent death) | any checkout at `391380c`; pass its `src/` as `CTRS_XVMM_SOURCE`. The trial extracted `git archive 391380c src` to `~/.cache/xvmm/ctrs-xvm22/xvmm-391380c` on both hosts |
| XSH runtime | `release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` (`conformance/runtime.json`). darwin-arm64 sha256 `4b0022dda40070cdd3f9e253a4f4b6e3fb3fc6b3fce5810c64c8ef569f09108f` (24,577,152 B); x86_64-linux sha256 `f3a93bb7f20b83c7bbf1f38fee2abf1546237dfc807b329f457f4083777a7de6` (32,182,120 B) | sentry: `~/.cache/xvmm/runtime-4b0022dda40070cd/xsh` (unsigned pin, sha verified); the trial signed a fresh copy to `~/.cache/xvmm/ctrs-xvm22/xsh-signed` (sha256 `d9e153984c508831d98b299cfcbdc15a9be9a156c9f27e89492ddf9d95bf91e9`, 24,434,784 B) with `codesign -s - --force --entitlements tests/host/hvf.plist`. Threadripper: `~/.cache/xvmm/runtime-f3a93bb7f20b83c7/xsh` |
| CTRS | `6765834376479a743da8f1140ede1eeac1b07b2d` (main 2027-01-02 00:59 -0800). Carries the trial `tests/xvmm-guest.xsh` (kill the daemon alone, `Writeback` disks, journaled disk up to 32 GiB), `docs/evidence/xvmm-guest.md` (says `391380c` ends the monitor with exit 0 on ordinary power-off and on parent death), and `d58b8b33` which adds `VIRTIO_MMIO`/`SERIAL_8250` to the arm64 config and restores `ctrs-x86_64.config` | scratch clone at the pin (`git clone --shared ~/repos/ctrs ctrs-src` then `git -C ctrs-src checkout 67658343…`) under `~/.cache/xvmm/ctrs-xvm22/` on each host; `~/repos/ctrs` stays read-only |
| CTRS trial engine | `cargo build --locked -p ctrs --features xvmm-trial --target-dir <scratch>/target` (trial-only; never install) | `~/.cache/xvmm/ctrs-xvm22/target/debug/ctrs` (sha256 per host in the record); contains the `XVMM did not stop cleanly` check |
| CTRS guest agent | `cargo build --locked -p ctrs-init` (static x86_64) and `CARGO_ENCODED_RUSTFLAGS="" cargo build --locked -p ctrs-init --target aarch64-unknown-linux-musl` (arm64) in the pinned clone; packed with `cargo xtask pack-guest INIT <scratch>/initramfs-<arch>.cpio` | `~/.cache/xvmm/ctrs-xvm22/initramfs-x86_64.cpio` and `initramfs-aarch64.cpio`; digests in the record |
| CTRS kernel source | Linux 7.3.7, sha256 `c4cbb90c12f90d59e49320b9ab0b5e7b7de0c15dd56ede5bc0c81ba16b30e59d` (162,692,888 B), pinned in `sources.lock.json`; 22 patches `guest/kernel/patches/*`; `guest/kernel/ctrs.config` (564 lines), `guest/kernel/ctrs-x86_64.config` (33 lines), `guest/kernel/build.sh` (`KARCH=arm64` default, `KARCH=x86_64`) | `cargo xtask kernel` / `cargo xtask kernel --arch x86_64` in the pinned clone |
| CTRS kernel artifacts | arm64 `guest/out/Image`: 20,199,432 B, Linux 7.3.7 `#1` built 2027-01-02 07:04:55 UTC, sha256 `5147e589e39053d02403e13a34e18028ae7bf33a26e5b2e577b734cbedb51845`; `.config` sha256 `4dd36613ce95d19f3aad3e53b3cc8e3ee24d900bc1967650f031aa477af30594`. x86_64 `guest/out/vmlinux-x86_64`: 34,976,912 B, Linux 7.3.7 `#2` built 2027-01-02 07:15:32 UTC, sha256 `8b20d77bd5256898f7b25ae2c24339e8bc5c7ee80956637788b5cf291a65ec20`; `.config-x86_64` sha256 `4c64905c8957db7eeb364b4e650c1b07ec3bc7b3a4732077fb48a2a348d5870d`. Config facts: all 485 `=y` lines of `guest/kernel/ctrs.config` appear in `.config`, and all 503 of `ctrs.config` minus its Arm lines plus `ctrs-x86_64.config` appear in `.config-x86_64`; the arm64 image has `CONFIG_VIRTIO_MMIO`, `CONFIG_SERIAL_8250`, `CONFIG_SERIAL_8250_CONSOLE`, `CONFIG_VIRTIO_PCI`, `CONFIG_VIRTIO_CONSOLE`, `CONFIG_EXT4_FS`, `CONFIG_VIRTIO_VSOCKETS`; the x86_64 one has those plus `CONFIG_X86_64`, `CONFIG_ACPI`, `CONFIG_PCI_MMCONFIG`, `CONFIG_HYPERVISOR_GUEST`, `CONFIG_KVM_GUEST` | untracked local build outputs in `~/repos/ctrs/guest/out` (configs and patch series at main `d58b8b33`, unchanged through `67658343`); copies at `~/.cache/xvmm/ctrs-xvm22/Image.aarch64` (+`Image.aarch64.config`) on sentry and `~/.cache/xvmm/ctrs-xvm22/vmlinux-x86_64` on threadripper |
| Journaled disk | 16 GiB sparse ext4 **with journal**: 17,179,869,184 B logical, sha256 `0e2712a93afd91e6c479b8588612db021f4714e021b107ec1e21b37b1c8a3706`; `dumpe2fs -h`: `has_journal`, Block count 4,194,304, Block size 4096, Overhead clusters 109,857, Reserved block count 0, Journal inode 8; `e2fsck -fn` clean on the template; (4,194,304−109,857)×4096 = 16,729,894,912 B. `du -k` 135,728 KiB on sentry and 86,020 KiB on threadripper. Never use `laputa-root.ext2` (`4a8d4e15…`, 512 MiB ext2, no journal; the trial's fixture disk) | `~/.cache/xvmm/ctrs-xvm22/worker.ext4` on both hosts; each run boots a fresh reflink/copy |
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
[--image IMAGE] [--worker DIR] [--cpus N] [--memory MIB] ENGINE XVMM RUNTIME KERNEL INITRD DISK` from
the pinned ctrs clone; it writes `vm.json`, sets `CTRS_*`, runs stock Docker against
the private socket, and sends SIGTERM then requires daemon exit 0. Use a fresh disk
copy per run. Record inputs' sha256, `uname -a`, SHAs.

The matrix and its defect-owner column are the 2027-01-02 investigation plan. The
[qualification record](#qualification-record) below gives what the requalification
observed after XVM-24, XVM-25 and the CTRS kernels landed; the plan's expectations
of missing behavior in the owner column are superseded by that record.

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

1. **Resolved by CTRS `d58b8b33` (main `67658343`).** At 540eeb26 `guest/kernel/ctrs-x86_64.config`
   was absent; main restores the 33-line config and the `KARCH=x86_64` build arm.
2. **Resolved by CTRS `d58b8b33` (main `67658343`).** `guest/kernel/ctrs.config` now enables
   `CONFIG_VIRTIO_MMIO`, `CONFIG_SERIAL_8250` and `CONFIG_SERIAL_8250_CONSOLE` alongside
   `VIRTIO_PCI`/`VIRTIO_CONSOLE`; the built arm64 `Image` was verified above to carry them.
3. **Resolved by XVMM `7386e50`/`4b59ed5` (in `391380c`).** FADT sleep block at 0x604/0x606,
   DSDT `\_S5`, and `board.write_port` reports `device.PowerOff` on SLP_EN with sleep type 0;
   CTRS `d95d9700` removed the `ctrs.xvmm_reset=1` workaround.
4. **Resolved by XVMM `682d042` (in `391380c`).** Linux monitors arm `PR_SET_PDEATHSIG`, Darwin
   monitors watch the parent PID; `tests/host/parent.xsh` covers both hosts, and the CTRS
   harness now kills the daemon alone and requires the VM to end.
5. **Resolved.** `~/repos/ctrs/guest/out/Image` and `vmlinux-x86_64` were built 2027-01-02
   from main's configs and patch series; their digests are above and the config-line check
   passes. `brew --prefix e2fsprogs` exists on sentry for `mke2fs`/`e2fsck`.
6. **Mutable image tag.** `tests/xvmm-guest.xsh` defaults to `alpine:3.21` (pull
   `--quiet`, tag mutable). The requalification passed
   `--image alpine@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab`
   (`linux/amd64` `2d8a1104…`, `linux/arm64` `e77b401c…`).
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
11. **e2fsck on the booted image.** `e2fsck -fn` on a disk after a guest session exits 0
    but prints stale superblock counts and `orphan_present` because a read-only check
    skips journal replay; `e2fsck -fy` on a copy replays the journal, corrects the
    counts, and the following `e2fsck -fn` is clean. The guest kernel's ext4 reports
    `recovery complete` on the next mount. The counts drift on every mount (the
    images below differ from the template's 4,084,439 free blocks), so `-fn` output on
    a used image is not a clean-filesystem predicate; `-fy` on a copy then `-fn` is.

## Qualification record

Requalification run 2027-01-02 on the pinned inputs above: XVMM `391380c6d2897b9c09e6b7c2b203c09391baf451`
(`git archive 391380c src` to `~/.cache/xvmm/ctrs-xvm22/xvmm-391380c` on each host), CTRS
`6765834376479a743da8f1140ede1eeac1b07b2d`, the kernels with the digests above, and
alpine `sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab`.

### Hosts and builds

- **sentry** (HVF): Darwin 27.3.0 arm64, Apple M5 Max, 18 CPUs, 48 GiB, macOS 27.3.1 (26C91).
  Runtime: fresh ad-hoc signed copy `~/.cache/xvmm/ctrs-xvm22/xsh-signed` (unsigned pin byte-identical to `4b0022dd…`; signed copy sha256 `d9e153984c508831d98b299cfcbdc15a9be9a156c9f27e89492ddf9d95bf91e9`).
  Docker client `~/.local/share/sentry-devenv/bin/docker` 27.3.1 against the engine's socket.
- **threadripper** (KVM): Linux 7.3.9-0-stable x86_64, AMD Ryzen 9 9950X, 32 threads, 60 GiB, `/dev/kvm` (nested=1).
  Runtime: `~/.cache/xvmm/runtime-f3a93bb7f20b83c7/xsh` (sha256 `f3a93bb7f20b83c7bbf1f38fee2abf1546237dfc807b329f457f4083777a7de6`). Docker client `/usr/bin/docker` 29.10.2.
- Trial engines were built from a scratch clone at CTRS main on each host (the active `~/repos/ctrs` was left untouched):
  `git clone --shared ~/repos/ctrs ctrs-src && git -C ctrs-src checkout 6765834376479a743da8f1140ede1eeac1b07b2d`,
  then `cargo build --locked -p ctrs --features xvmm-trial --target-dir ~/.cache/xvmm/ctrs-xvm22/target`,
  `cargo build --locked -p ctrs-init --target-dir ~/.cache/xvmm/ctrs-xvm22/target`,
  `cargo xtask pack-guest ~/.cache/xvmm/ctrs-xvm22/target/debug/ctrs-init ~/.cache/xvmm/ctrs-xvm22/initramfs-x86_64.cpio`.
  On sentry: the same `ctrs` build plus `CARGO_ENCODED_RUSTFLAGS="" cargo build --locked -p ctrs-init --target aarch64-unknown-linux-musl --target-dir ~/.cache/xvmm/ctrs-xvm22/target` and `cargo xtask pack-guest …/ctrs-init ~/.cache/xvmm/ctrs-xvm22/initramfs-aarch64.cpio`.
  Digests, sha256: threadripper `ctrs` `34757742e2c939b6675cd98c653389296227df2f128c59f3665a6fe166644920`, `ctrs-init` `b0648ef103eb41e16b5f6e3d7f20551c08b0810a3babb28b0f246118968c02ad`, `initramfs-x86_64.cpio` `4672339fe1a468f3987d33efc13017ae76c3f7f5e8966639fac5eee7e3f25dcb`; sentry `ctrs` `5e971bbbb6e028c6f1dd826ac5c75bd3082549e0a962132d54c07c72212191a7`, `ctrs-init` `fea496bda880583143c36d31d460de7342250dacb34341eaa4d1ea751c3d1e6c`, `initramfs-aarch64.cpio` `76fa8f46ccfa2e952874de6a11654f2b8e28da75bf0ffd35c8e038e7ddcd9387`.
  Both engines contain the trial-only `XVMM did not stop cleanly` check.
- The Docker client is stock (`/usr/bin/docker` 29.10.2 on threadripper, `~/.local/share/sentry-devenv/bin/docker` 27.3.1 on sentry), pointed by the harness at the engine's socket with `DOCKER_HOST=unix://<scratch socket>`, and the image is the pinned digest.

### Threadripper (Linux x86-64 KVM)

Commands, run from `~/.cache/xvmm/ctrs-xvm22/ctrs-src` with `TMPDIR=$PWD/.work/tmp`:

```sh
sh bootstrap/buildlib-tasks tests/xvmm-guest.xsh --cpus 2 --memory 1024 \
  --image alpine@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab \
  --worker ~/.cache/xvmm/ctrs-xvm22/worker \
  ~/.cache/xvmm/ctrs-xvm22/target/debug/ctrs ~/.cache/xvmm/ctrs-xvm22/xvmm-391380c \
  ~/.cache/xvmm/runtime-f3a93bb7f20b83c7/xsh ~/.cache/xvmm/ctrs-xvm22/vmlinux-x86_64 \
  ~/.cache/xvmm/ctrs-xvm22/initramfs-x86_64.cpio ~/.cache/xvmm/ctrs-xvm22/worker.ext4
```

(`--worker` with a 16 GiB `worker.ext4`; the same command without `--worker` ran on a fresh 1 GiB journaled disk.)

- Harness `--worker`: exit 0. Five VM boots (prepare 7511 ms; two build workers 7103/7147 ms; the crash worker's crash and rebuild boots 7526/3685 ms). All three workers built without network, returned 2 changes each, and produced identical `out/result.txt` sha256 `8491a2bda7deb578633f1f3fdde6ebce7d08433df6ac5944d22e9f97507c863f`. The crash worker's daemon was killed alone mid-build (cache past 16 MiB); its VM ended by itself, and the rebuilt worker kept `/cache/kept` and returned the same result. No ERROR or WARN in the log.
- Harness without `--worker`, 1 GiB journaled disk: exit 0; "Docker API, read-only workspace and persistent cache passed"; the full-disk update was refused with "No space left" and finished by running it again.

Sparse capacity and lifecycle (a small XSH witness, `~/.cache/xvmm/ctrs-xvm22/witness.xsh`, booted a fresh reflink copy of `worker.ext4` in four phases with the same engine/kernel/initramfs and `--cpus 2 --memory 1024`):

- Guest `/sys/block/vda/size` = 33,554,432 sectors (16 GiB device); `/sys/block/vda/queue/write_cache` = `write back`.
- Guest `df -B1 /cache` total: **16,729,894,912 B** = (4,194,304 − 109,857) × 4096, i.e. the full `dumpe2fs -h` block count minus its overhead clusters, on every boot. Used 8,564,736 B before the probe write and 8,568,832 B after (one 4 KiB block); after the crash phase used 42,127,360 B.
  The plan's "df total equals blocks×4096" was off by the 109,857 overhead clusters (blocks×4096 = 17,179,869,184 B, the device size); `df` reports usable blocks, and its total matches `dumpe2fs -h` exactly.
- Host disk: `ls -l` 17,179,869,184 B throughout; `du -k` 94,404 KiB after power-off and restart, 135,368 KiB after the 33 MiB writer and restart — sparse.
- `dumpe2fs -h`: `has_journal`, Block count 4,194,304, Block size 4096, Overhead clusters 109,857, Journal inode 8 on every snapshot.
- Ordinary power-off (SIGTERM daemon after a container wrote+synced `/cache/probe`, no reset flag): daemon exit 0 about 100 ms after SIGTERM; console `ACPI: PM: Preparing to enter system sleep state S5` then `reboot: Power down`; no i8042 reset.
- Restart on the same disk: `/cache/probe` read back `witness-probe`; console `EXT4-fs (vda): recovery complete`; daemon power-off exit 0; `df` unchanged.
- Parent death mid-write: wrote+synced `/cache/kept`, then a writer container wrote 8 MiB chunks (`du -sm /cache` = 33); daemon pid 314451, its only child monitor pid 314483; `kill -KILL` the daemon only; the monitor was gone after about 50 ms (limit 10 s). Restart on the same disk read back `kept` and `witness-probe`, console `recovery complete`, daemon power-off exit 0.
- Interrupted shutdown (second small XSH witness, `interrupt.xsh`, fresh 16 GiB copy): a container wrote+synced `/cache/kept`, then SIGTERM the daemon and 5 ms later SIGKILL it while it was still alive; daemon ended by signal 137, monitor gone about 50 ms later (PDEATHSIG). Host `ls -l` 17,179,869,184 B, `du -k` 94,364 KiB. Restart on the same disk read back `kept`, `df` total 16,729,894,912 B used 8,568,832 B, console `EXT4-fs (vda): recovery complete` then `reboot: Power down`, daemon exit 0. `e2fsck -fn` 0 with stale counts (4,082,355 vs counted 4,082,366 free blocks), `-fy` on a copy `recovering journal` exit 1, then `-fn` clean.
- `e2fsck`: `e2fsck -fn` on the image exits 0 at every checkpoint but prints stale superblock counts and `orphan_present` because a read-only check skips journal replay (see risk 11). `e2fsck -fy` on a copy replays the journal: "recovering journal", corrects free block/inode counts (on-disk 4,084,439 vs counted 4,082,366 at the first checkpoint; 4,074,162 vs 4,074,173 after the crash), exit 1 ("FILE SYSTEM WAS MODIFIED"), and the following `e2fsck -fn` is clean with exit 0.

Logs: `~/.cache/xvmm/ctrs-xvm22/evidence/threadripper-{harness,harness-noworker,witness,interrupt}.log` and `threadripper-console/console-{poweroff,restart,killed,recovered,interrupted}.log` on sentry.

### Sentry (Apple Silicon HVF)

Commands, run from `~/.cache/xvmm/ctrs-xvm22/ctrs-src`; paths are the same scratch layout as threadripper except `xsh-signed`, `Image.aarch64`, `initramfs-aarch64.cpio`, and `PATH` includes `$(brew --prefix e2fsprogs)/sbin` and `~/.local/share/sentry-devenv/bin`:

```sh
sh bootstrap/buildlib-tasks tests/xvmm-guest.xsh --cpus 2 --memory 1024 \
  --image alpine@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab \
  --worker ~/.cache/xvmm/ctrs-xvm22/worker \
  ~/.cache/xvmm/ctrs-xvm22/target/debug/ctrs ~/.cache/xvmm/ctrs-xvm22/xvmm-391380c \
  ~/.cache/xvmm/ctrs-xvm22/xsh-signed ~/.cache/xvmm/ctrs-xvm22/Image.aarch64 \
  ~/.cache/xvmm/ctrs-xvm22/initramfs-aarch64.cpio ~/.cache/xvmm/ctrs-xvm22/worker.ext4
```

- Harness `--worker` on the 16 GiB `worker.ext4`: exit 0. Five VM boots (prepare 10,729 ms; two build workers 18,127/18,978 ms; the crash worker's crash and rebuild boots 19,613/12,295 ms). All three workers built without network, returned 2 changes each, and produced identical `out/result.txt` sha256 `8491a2bda7deb578633f1f3fdde6ebce7d08433df6ac5944d22e9f97507c863f` — the same digest as threadripper. The crash worker's daemon was killed alone mid-build and its VM ended by itself; the rebuilt worker kept `/cache/kept`. No ERROR or WARN in the log; four clean engine shutdowns.
- Sparse capacity and lifecycle (`witness.xsh`, fresh reflink copy of `worker.ext4`, four phases, `--cpus 2 --memory 1024`):
  - Guest `/sys/block/vda/size` = 33,554,432 sectors; `/sys/block/vda/queue/write_cache` = `write back`.
  - Guest `df -B1 /cache` total **16,729,894,912 B** = (4,194,304 − 109,857) × 4096 on every boot; used 8,900,608 B before the probe write and 8,904,704 B after; 76,017,664 B after the crash phase.
  - Host disk: `ls -l` 17,179,869,184 B throughout; `du -k` 144,720 KiB after power-off and restart, 210,272 KiB after the 33 MiB writer and restart.
  - `dumpe2fs -h`: `has_journal`, Block count 4,194,304, Block size 4096, Overhead clusters 109,857, Journal inode 8.
  - Ordinary power-off: daemon exit 0 about 600 ms after SIGTERM; console `reboot: Power down` (PSCI SYSTEM_OFF; no ACPI line on arm64); no reset.
  - Restart on the same disk: `/cache/probe` read back `witness-probe`; console `EXT4-fs (vda): recovery complete` then `reboot: Power down`; daemon exit 0 about 4,500 ms after SIGTERM (within CTRS's 10 s shutdown wait).
  - Parent death mid-write: wrote+synced `/cache/kept`, writer container filled `/cache` past 16 MiB; daemon pid 1718, its only child monitor pid 1767; `kill -KILL` the daemon only; the monitor was already gone at the first 50 ms check. Restart on the same disk read back `kept` and `witness-probe`, console `recovery complete`, daemon power-off exit 0 about 5,400 ms after SIGTERM.
  - Interrupted shutdown (`interrupt.xsh`, fresh copy): wrote+synced `/cache/kept`, SIGTERM the daemon and SIGKILL it 5 ms later while still alive; daemon ended by signal 137, monitor gone at the first 50 ms check; `ls -l` 17,179,869,184 B, `du -k` 144,688 KiB. Restart read back `kept`, `df` total 16,729,894,912 B used 8,904,704 B, console `recovery complete` then `reboot: Power down`, daemon exit 0.
  - `e2fsck`: same as threadripper — `e2fsck -fn` on the image exits 0 with stale counts (on-disk 4,084,439 vs counted 4,082,284 free blocks at the first checkpoint, 4,065,888 vs 4,065,899 after the crash phase, 4,082,273 vs 4,082,284 after the interrupted shutdown); `-fy` on a copy prints `recovering journal`, corrects entries and exits 0 or 1; the following `-fn` is clean with exit 0.
  - The `console-killed.log` capture for the parent-death boot ends mid-boot because the monitor was killed before it flushed more of the guest console; the restart console after it shows the journal replay.

Logs: `~/.cache/xvmm/ctrs-xvm22/evidence/sentry-{build,witness,interrupt,harness}.log` and `sentry-console/console-{poweroff,restart,killed,recovered,interrupted}.log` on sentry.

### Defects and observations

- **XVMM boot-x86 CPUID topology normalization (not blocking).** On threadripper KVM the CTRS Linux 7.3.7
  guest logs `[Firmware Bug]: CPU   1: APIC ID mismatch. CPUID: 0x0000 APIC: 0x0001` and `/proc/cpuinfo`
  reports `initial apicid: 0` on CPU 1 while `apicid: 1`. Cause, checked against Linux 7.3.7
  `arch/x86/kernel/cpu/topology_common.c`, `topology_ext.c` and `topology_amd.c`: KVM's
  `KVM_GET_SUPPORTED_CPUID` leaf 0xB subleaf 0 carries EAX/EBX/ECX = 0; `processor.features()`
  (`src/boot/x86/processor.xsh`) patches only EDX to the vCPU id, so Linux rejects the leaf
  (`!sl.num_processors || sl.type == 0`), sets no `X86_FEATURE_XTOPOLOGY`, and falls back to AMD
  TopoExt leaf 0x8000001E whose EAX extended APIC ID is 0 for every vCPU and is not patched. The
  LAPIC ID itself is right (`apicid: 1`), so scheduling and interrupts are unaffected and all
  witnesses pass; the wrong `initial_apicid` and topology data remain. Owning unit: XV1 boot-x86
  (`src/boot/x86/processor.xsh` `features`). A fix should fill leaf 0xB (EAX/EBX/ECX/EDX) per vCPU or
  patch leaf 0x8000001E EAX, matching Firecracker's CPUID normalization.
- **CTRS guest powers off without unmounting ext4 (not blocking).** The agent syncs and reboots; ext4
  stays mounted, so the host image keeps `needs_recovery` and `e2fsck -fn` prints stale counts until
  the next guest mount replays the journal (risk 11). The next mount logs `EXT4-fs (vda): recovery complete`,
  synced files survive, and `e2fsck -fy` on a copy then `-fn` is clean. Owning side: CTRS `ctrs-init`
  shutdown path, if a clean superblock on the host image is wanted.
