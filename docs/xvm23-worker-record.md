# XVM-23 worker record: a pinned fleet build in XVMM machine branches

On 2027-01-02 a pinned usr-hook build (`~/usr/tools/usr-hook`) ran as three concurrent branches of one stopped XVMM disk, two at a time, through the CTRS `--worker` harness ([tests/xvmm-guest.xsh](https://github.com/joshuarli/ctrs/blob/6765834376479a743da8f1140ede1eeac1b07b2d/tests/xvmm-guest.xsh)) at CTRS `67658343`. On Threadripper x86-64 KVM and Apple Silicon HVF all three workers built the same read-only input offline, the third worker's engine was killed with SIGKILL mid-build and restarted on the same disk, every worker stopped cleanly, passed `e2fsck -fn` and returned the same artifact digests. This is trial evidence for [XVM-23](../work/tickets/XVM-23.json), not conformance, isolation or production evidence; the gaps are listed below.

## Pinned inputs

| Input | Value | Place |
| --- | --- | --- |
| XVMM | `391380c6d2897b9c09e6b7c2b203c09391baf451`; `src/main.xsh` SHA-256 `97899acbc7c8e5e9697d231dc68855c7631394c8ed4aa06fa94007760a0eb77c`; `src` tree digest `c7ad5919006911d3ea489938ea23a47e1a2dacca0be589f0273296cd166d8176` | `git archive` of `391380c`, passed as CTRS `CTRS_XVMM_SOURCE` (`xvmm-src/src`) |
| XSH runtime | `release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb`; unsigned sentry digest `4b0022dda40070cdd3f9e253a4f4b6e3fb3fc6b3fce5810c64c8ef569f09108f`; signed sentry copy `d5e6bcc57c2dd9bc039d45a9cbcf51beaf8e6eaed89239bc26ab54c54d59078f` (hypervisor entitlement); threadripper `f3a93bb7f20b83c7bbf1f38fee2abf1546237dfc807b329f457f4083777a7de6` | sentry `~/.cache/xvmm/signed-4b0022dda40070cd-ed6ae1ea/xsh`; threadripper `~/.cache/xvmm/runtime-f3a93bb7f20b83c7/xsh` |
| CTRS | `6765834376479a743da8f1140ede1eeac1b07b2d` | clean `git archive` clone; `~/repos/ctrs` working tree was not modified (it carries uncommitted changes) |
| CTRS trial engine | arm64 `trial-arm64/debug/ctrs` 39,754,200 B, SHA-256 `1f8d50461c374ce49796cb87120b9e271130fc1a8a8f6304cfa8f3aa38e69681`; x86_64 `trial-target/x86_64-unknown-linux-musl/debug/ctrs` 61,095,672 B, SHA-256 `a17df4f060dd56d1854e4dc236dde3043f891695e4ea82e8605ce4911e470da0` | `cargo build --locked` with `--features xvmm-trial` and `CTRS_GIT_COMMIT=67658343…`; arm64 with `nightly-2026-11-09` locally, x86_64 in `ctrs-builder:x86_64-unknown-linux-musl` (`46489f5142c19fd9c4104e202957ee8729fb0112376193335aef5fdcee8d0f51`) |
| CTRS guest agent | arm64 release `ctrs-init` `f0f43d458df4686820dfffd7a4fc5c6036c69c8556c97ee13f6cc3c5133d3530`, packed `arm-fresh.cpio` SHA-256 `d9859ecc57e61eb9da022ef61518afa7e03e967c91f2493261d98a724c23225c`; x86_64 release `ctrs-init` `7e34999a1ac62e5c78c19bd03e150ce9688bcbb96792dc3922777748293dfc64`, packed `x86.cpio` SHA-256 `5feb9dab54d86de559b3b51f7018d877ff20104c5bbd7faa9842f118a64508c6` | `cargo build --locked --release -p ctrs-init --target <triple>` from the pinned clone and `cargo xtask pack-guest`. Prebuilt sentry `guest/out/initramfs.cpio` (init `8e45b180…`) was not used |
| CTRS kernels | arm64 `Image` 20,199,432 B, SHA-256 `5147e589e39053d02403e13a34e18028ae7bf33a26e5b2e577b734cbedb51845`; x86_64 `vmlinux-x86_64` 34,976,912 B, SHA-256 `8b20d77bd5256898f7b25ae2c24339e8bc5c7ee80956637788b5cf291a65ec20` | CTRS main `guest/out/`, copied unmodified |
| Stopped disk | sentry `worker.ext4`: 16 GiB sparse ext4, `has_journal`, 4 KiB blocks, UUID `5c7bb1fc-03bf-4ba6-ab6d-b59b03e7c084`, clone of `~/.cache/xvmm/ctrs-xvm22/worker.ext4` (source SHA-256 `0e2712a9…` in its `inputs.md`); threadripper `worker8.ext4`: 8 GiB sparse ext4, `has_journal`, 4 KiB blocks, UUID `e878f24e-59c5-412a-b81a-6e093234a132`, SHA-256 `6f9da2aad0eb1915bcf35a55eed515f4b5f13753c6348a80c2aeedadf0b06e2d` | made with `truncate` + `mke2fs -q -t ext4 -F -b 4096 -m 0 -E lazy_itable_init=1,nodiscard`. Both under the harness's 32 GiB `--worker` limit |
| Pinned fleet build | usr `8931d41207894f2a62f88221d50879a93d4f5501`, subset `tree` (tools/usr-hook without `rust-toolchain.toml`, tools/mail, tools/agent-disk-pressure/src, dotfiles base launchers `agent-disk-pressure`, `agent-mail`, `subagent-bridge-guard[.xsh]`) + `vendor` (24 crates from `cargo vendor --locked`) + `build`; input digest `bb374d52843840efa6f41a20dc126ab12654915716be09f41912f1d460bc8d9a` (1406 files); `build` SHA-256 `3b2015149ab77d2c7af21d71147f2a4cf0a33cdc616e3b7761ee853682171ef0` | worker input DIR |
| Guest image | `rust:1-slim-trixie@sha256:80ef3a39857119e38e07dec5b547e64e0834a0454a94786fd3b4addf82d18f97` (rustc/cargo 1.101.0) | pinned by index digest; not a mutable tag |
| Expected artifact | x86_64: `usr-hook` ELF 1,441,888 B, SHA-256 `cf6ff6ebaa40de038fd22be1981a97612f4d67fe3265e3562f51095c9f755bdd`; `usr-hook.sha256` 65 B (the digest plus newline), SHA-256 `77ae505a36c7d19ebfa95cc485fbe67cd701074ccd1725a81afb2cd04562f3c6`. arm64 (result, three workers agree): `usr-hook` SHA-256 `ee23675009ce7b627069daf1f10088a64a205b88c6116b3b379fd27467000695`; `usr-hook.sha256` SHA-256 `33835a50ae21134ce37f4d7f8d7ab057d156584cc32c181208e0e17e9e6e274e` | x86_64 expected digests equal a host offline container build of the same input and image (threadripper `docker run --rm --network=none … sh -eu /src/build`). The arm64 artifact is a separate architecture's ELF, built inside the arm64 guest image; its expected digest is the agreement of the three independent HVF workers |

## The pinned build

`input/build` (the worker runs `sh -eu /src/build` with the input at `/src`):

```sh
#!/bin/sh
# Offline pinned build of usr-hook from usr 8931d412; inputs must stay unchanged.
set -eu
digest() (
  cd /src
  find tree vendor -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1
)
if [ -e /sys/class/net/eth0 ]; then
  echo "unexpected eth0 in the worker" >&2
  exit 1
fi
before=$(digest)
if [ "$before" != "bb374d52843840efa6f41a20dc126ab12654915716be09f41912f1d460bc8d9a" ]; then
  echo "pinned input digest mismatch: $before" >&2
  exit 1
fi
rustc --version
cargo --version
export CARGO_HOME=/cache/cargo CARGO_TARGET_DIR=/cache/target
cd /src/tree/tools/usr-hook
cargo build --release --locked --offline \
  --config 'source.crates-io.replace-with="vendored-sources"' \
  --config 'source.vendored-sources.directory="/src/vendor"'
mkdir -p /src/out
cp /cache/target/release/usr-hook /src/out/usr-hook
sha256sum /src/out/usr-hook | cut -d' ' -f1 > /src/out/usr-hook.sha256
after=$(digest)
if [ "$after" != "$before" ]; then
  echo "inputs changed during the build: $before $after" >&2
  exit 1
fi
```

The build reads only `/src/tree` and `/src/vendor`, writes only `/cache` (CARGO_HOME and target) and `/src/out`, and refuses an unexpected `eth0` or a changed input digest.

## Commands

Threadripper, from `~/.cache/xvmm/xvm23-worker/run`:

```sh
W=/home/josh/.cache/xvmm/xvm23-worker
cd "$W/run"
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export TMPDIR="$PWD/.work/tmp"
sh "$W/ctrs-src/bootstrap/buildlib-tasks" "$W/ctrs-src/tests/xvmm-guest.xsh" \
  --cpus 2 --memory 1024 \
  --image "rust:1-slim-trixie@sha256:80ef3a39857119e38e07dec5b547e64e0834a0454a94786fd3b4addf82d18f97" \
  --worker "$W/input" \
  "$W/trial-target/x86_64-unknown-linux-musl/debug/ctrs" \
  "$W/xvmm-src" "/home/josh/.cache/xvmm/runtime-f3a93bb7f20b83c7/xsh" \
  "$W/ctrs-out/vmlinux-x86_64" "$W/ctrs-out/x86.cpio" "$W/worker8.ext4"
```

Sentry, from `.work/tmp/xvm23/run` in the worktree:

```sh
W=/Users/josh/repos/laputa-systems/xvmm/.work/wt/xvm23-worker/.work/tmp/xvm23
cd "$W/run"
export PATH="$(brew --prefix e2fsprogs)/sbin:$PATH"
export TMPDIR="$PWD/.work/tmp"
sh "$W/ctrs-67658343/bootstrap/buildlib-tasks" "$W/ctrs-67658343/tests/xvmm-guest.xsh" \
  --cpus 2 --memory 1024 \
  --image "rust:1-slim-trixie@sha256:80ef3a39857119e38e07dec5b547e64e0834a0454a94786fd3b4addf82d18f97" \
  --worker "$W/input" \
  "$W/trial-arm64/debug/ctrs" \
  "$W/xvmm-src" "/Users/josh/.cache/xvmm/signed-4b0022dda40070cd-ed6ae1ea/xsh" \
  "$W/ctrs-out/Image" "$W/ctrs-out/arm-fresh.cpio" "$W/worker.ext4"
```

## Host results

### Threadripper (Linux x86-64 KVM)

The threadripper command above ran twice: once with the unmodified harness (`run`, log `tr-trial.log`, 10:18:00Z–10:21:22Z), and once with a scratch copy of the harness that only keeps each worker's host tree after the build (`run-keep`, log `tr-keep-trial.log`, 10:29:30Z–10:32:05Z). The second run exists to retain explicit artifacts; its assertions and checks are the same. Raw logs stayed in scratch under `.work/tmp/xvm23` on sentry and `~/.cache/xvmm/xvm23-worker/run*` on threadripper.

- Host: `threadripper`, Linux 7.3.9-0-stable x86_64, 32 cores, `/dev/kvm` present; disk `worker8.ext4` 8 GiB sparse ext4 with journal.
- Prepare phase: guest booted in 3.5 s, image pull 84 s (first run), `Docker API, read-only workspace and persistent cache passed` (the prepare container mounts the workspace `:ro`, `touch /src/denied` is refused, `/cache/value` persists, and `/sys/block/vda/queue/write_cache` reads `write back`); engine stopped cleanly on SIGTERM (`engine shutting down signal=15`, `VM stopping for shutdown`).
- Two workers ran at once in separate cloned roots and data disks: `Finished release profile in 29.09s` and `30.08s` (first run); each stopped cleanly with SIGTERM and `e2fsck -fn` exited 0 (harness checks; `e2fsck 1.47.4` prints once per worker).
- Third worker: the engine was killed with SIGKILL once `/cache` passed 16 MiB; its log has no graceful shutdown line. The VM monitor ended by itself (harness `kill_daemon` checks the monitor is gone within 10 s). A new engine started on the same disk, found `/cache/kept` that was synced before the kill, rebuilt in 29.90 s, stopped cleanly and passed `e2fsck -fn`.
- Lifecycle markers in the log: 5 `engine ready` lines (prepare, the two concurrent workers, the crash worker and the rebuild worker), 5 `VM booted`, 4 `engine shutting down signal=15` / `VM stopping for shutdown` pairs, and 3 `e2fsck 1.47.4` runs; the crash worker is the one engine with no shutdown line.
- Output of both runs:
  `all three workers returned the same results:`
  `usr-hook cf6ff6ebaa40de038fd22be1981a97612f4d67fe3265e3562f51095c9f755bdd`
  `usr-hook.sha256 77ae505a36c7d19ebfa95cc485fbe67cd701074ccd1725a81afb2cd04562f3c6`
  Both digests equal the expected host offline-build digests.
- Retained artifacts from `run-keep` under `~/.cache/xvmm/xvm23-worker/keep/worker-*` (`worker-EieGGe`, `worker-MOCkOJ`, `worker-OhhEKl`): each slot's `tree/out/usr-hook` hashes to `cf6ff6eb…` and `tree/out/usr-hook.sha256` to `77ae505a…`; each slot's `tree/tree` + `tree/vendor` input digest is unchanged `bb374d52…`, with only the harness's `host-change` and `out` added to the host tree.
- Cleanup: `run/.work/tmp` and `run-keep/.work/tmp` were empty after each run, no xvm23 processes or sockets remained, the host input digest stayed `bb374d52…`, and `worker8.ext4` stayed SHA-256 `6f9da2aa…` with `e2fsck -fn` exit 0.

### Sentry (Apple Silicon HVF)

The sentry command above ran at 10:52:01Z–10:59:32Z (7 min 31 s, of which 146.8 s was the first image pull over HVF and 34–40 s were worker boot times under host load) and exited 0. Log: `sentry-trial.log` (174 lines).

- Host: `sentry`, Darwin 27.3.0 arm64 (Apple Silicon HVF), runtime `release-07c42cdad…` pinned and ad-hoc signed with the hypervisor entitlement; disk `worker.ext4` 16 GiB sparse ext4 with journal (clone of `~/.cache/xvmm/ctrs-xvm22/worker.ext4`, SHA-256 `0e2712a9…`); kernel CTRS `Image` `5147e589…`; initramfs fresh arm64 `arm-fresh.cpio` `d9859ecc…`; engine `trial-arm64/debug/ctrs` `1f8d5046…`; XVMM source `xvmm-src` at `391380c`.
- Prepare phase: guest booted in 5.8 s, image pulled `rust@sha256:80ef3a398571…` (platform `linux/arm64`, 146.8 s), `Docker API, read-only workspace and persistent cache passed`; engine stopped cleanly on SIGTERM (`engine shutting down signal=15`, `VM stopping for shutdown`).
- Two concurrent workers: both monitors booted (34.5 s and 35.2 s under load 8–10), each built in its own clone with its own cache: `Finished release profile in 35.17s` and `34.72s`; both stopped cleanly on SIGTERM and passed `e2fsck -fn`.
- Third worker: engine killed with SIGKILL once `/cache` passed 16 MiB (no graceful shutdown line); its VM monitor ended by itself within the harness's 10 s wait; a new engine started on the same disk, found the synced `/cache/kept`, booted in 40.6 s, rebuilt in 26.26 s, stopped cleanly and passed `e2fsck -fn`.
- Output:
  `all three workers returned the same results:`
  `usr-hook ee23675009ce7b627069daf1f10088a64a205b88c6116b3b379fd27467000695`
  `usr-hook.sha256 33835a50ae21134ce37f4d7f8d7ab057d156584cc32c181208e0e17e9e6e274e`
  All three HVF workers agree on the arm64 artifact. The digests differ from the x86_64 artifact because the built ELF is arm64.
- Lifecycle markers: 5 `engine ready`, 5 `VM booted`, 4 `engine shutting down signal=15` / `VM stopping for shutdown` pairs, 3 `e2fsck 1.47.4` runs; the crash worker is the one engine without a shutdown line. Four `connection dropped: no head within the deadline` daemon lines appear on HVF only (a peer opened the Docker socket and sent no request head within the daemon's read deadline; `crates/ctrs/src/daemon/api.rs` `serve_requests`); they did not affect the run. `no NAT uplink; host-bound connections use vsock` appears at boot and during builds.
- Cleanup: `run/.work/tmp` was empty after the run; no xvmm/ctrs process from the run remained; the harness's per-run sockets under `~/.s` were removed (`ctrs-agent-39605-0` and `*-t1092` directories under `~/.s` predate this run); the host input digest stayed `bb374d52…`; `worker.ext4` stayed 133 MiB on disk, SHA-256 `0e2712a9…` and `e2fsck -fn` exit 0.
- Unlike the threadripper `run-keep` pass, the sentry run used the unmodified harness, so the worker host trees were removed at exit; the explicit artifacts on sentry are the returned digests above, and the actual files are retained only from the threadripper `run-keep` slots.

## What XVM-23's done_when shows

- **Concurrent branches of one stopped disk complete the same pinned build.** The prepared disk and engine metadata are cloned per worker; two workers build simultaneously at `--cpus 2 --memory 1024`, and all three return identical artifact digests on both graders. (The third worker rebuilds after its crash.)
- **Read-only inputs.** The prepare container mounts the workspace `:ro` and its `touch /src/denied` check is refused; the worker build verifies the exact input digest `bb374d52…` before and after building, and the host input directory and each retained host tree's `tree` and `vendor` are unchanged afterwards. CTRS's worker build container mounts `/src` read-write (see gaps), so read-only during the build itself rests on those content checks, not on a kernel read-only mount.
- **Separate caches.** Each worker is a separate clone root (`data.img`, `data`, `state`) with its own engine store, container volume `/cache`, `CARGO_HOME=/cache/cargo` and target `/cache/target`; no cache is shared between workers, and the killed worker's rebuilt container finds only its own synced `/cache/kept`.
- **Denied egress.** The guest VM config has no network interface (only vsock); the build container runs `--network=none`; the build script refuses `/sys/class/net/eth0`; the harness asserts no `eth0` before starting the build; CTRS's daemon reports no NAT uplink. Host firewall rules are not qualified (CTRS gap).
- **Explicit artifacts.** Each worker applies `out/usr-hook` and `out/usr-hook.sha256` back to its own host tree; the harness compares and prints their SHA-256 digests, which agree across all three workers on each host, and on x86_64 equal the pinned expected digest from a host offline container build. The `run-keep` copies retain the actual files on threadripper; on sentry the explicit artifacts are the returned digests (see gaps).
- **Cancellation.** SIGKILL of the third worker's engine daemon alone mid-build ends its VM monitor without help (XVMM parent death, `391380c`), and a fresh engine on the same disk continues and completes the build with the previously synced cache intact.
- **Cleanup.** Every worker stops cleanly on SIGTERM with the monitor exiting 0, `e2fsck -fn` passes on every worker data disk, the harness removes its run scratch roots and sockets under `TMPDIR`/`~/.s`, and the source disk and input are unchanged.

## CTRS-side gaps (reported, not fixed here)

1. The `--worker` build container mounts the volume at `/src` read-write (`build_argv` in the CTRS harness); only the prepare container uses `:ro`. Kernel-enforced read-only inputs during the build would need a CTRS change (separate output mount or copy). This record proves input immutability by digest checks.
2. The harness compares and prints worker output digests but deletes the per-worker host trees (`fs.tempdir_in`) at exit; keeping the actual `out/` files required a scratch copy of the harness (`run-keep`). CTRS could keep artifacts or copy them to a chosen directory.
3. The default `--image` remains the mutable tag `alpine:3.21`; this record passes the pinned digest explicitly. Pinning the default or requiring a digest would make a run reproducible by default.
4. Egress denial is guest-side and container-side (`--network=none`, no eth0, no virtio-net) and CTRS says its own firewall rules are unqualified; host firewall/sysctl qualification remains CTRS roadmap work.
5. `e2fsck` must be on `PATH` (`$(brew --prefix e2fsprogs)/sbin` on macOS, `/sbin` on a minimal Linux PATH); the harness does not locate e2fsprogs itself.
6. HVF caps guests at 1 GiB (`--memory 1024`); larger builds need the CTRS/VMM memory work, not done here.
7. CTRS owns its kernels, guest protocol and staged workspaces; any defect found here belongs to the XV1 unit owning its cause.
