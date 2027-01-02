# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

**XV1 on Threadripper.** Use the primary checkout and a dedicated controller. No scratch result counts toward main. Run signed preflight on each landing before publication. After a shared epoch it requires a new reviewed gain. Only the coordinator signs, lands or publishes. Compare the controller head with Git and the remote before continuing. Never initialize over a missing live store or take over a claim based on its age.

**Live score.** On 2027-01-02T02:42Z the Threadripper controller at `dead7be` counts **401 of 640** required cases under evaluator `1ea092df`: host 11/11, boot-x86 15/15, serial-irq 8/8, memory-queue 22/22, api 48/48, block 52/52, net 11/11, vsock 9/9, pci 11/11, state 10/10, snapshot 37/37, integration 26/26, confinement 7/7, qualification 8/8, arm64-kvm 0/187, arm64-hvf 126/178. Refresh this line from `dev/lanes.xsh status` at each epoch; the controller state is local to Threadripper.

```sh
cd "$HOME/repos/laputa-systems/xvmm" || exit 1
unset XVMM_KVM_HOST
export XVMM_STATE="$HOME/.local/state/xvmm/xv1-threadripper"
export TMPDIR="$PWD/.work/tmp" USR_DELEGATION=native
git status -sb
git rev-parse HEAD
git worktree list
test -d "$XVMM_STATE/store.git" &&
  agent-admit --class qualification --memory-max 512M --pids-max 128 --wait 90s -- timeout 30 bootstrap/buildlib-tasks dev/lanes.xsh status
```

Use [lane commands](lanes.md) with this environment. Allow 3 GiB, 384 processes and 300 seconds of admission wait for a full grade with a 900-second outer timeout. For preflight run `agent-admit --class qualification --memory-max 768M --pids-max 256 --wait 180s -- timeout 240 bootstrap/buildlib-tasks dev/tasks.xsh run preflight`. It requires a signed gain at HEAD. The shared controller stores the accepted report by exact commit. After landing fast-forward local main to `refs/xvmm/main`, check the protected ID set and publish only the approved tip.

The owner authorized opening XV1 on Threadripper after evaluator and review qualification. Start at `~/repos/laputa-systems/xvmm` with the live controller above. Keep all 640 required IDs. ARM hardware, sealed Crabc, broader consumer coverage and upstream variant replay remain required for qualification. Snapshot implementation belongs to XV1.12. Do not extend the rehearsal to finish the product.

**First live gain.** Evaluator `833ad32ef5eef21fa9ba36af5cfbed2e331f8f2c` graded `ac4fafe` at 56/640, including all 11 host IDs. The clean scout identified boot as the first incomplete unit. The reviewed `ee4a274` matched 45/45 focused plays and gained `BOOT-X86/asterinas`, `smp2` and `smp4` without losses for 59/640. See [the ACPI control](../tests/host/acpi.xsh). Use live status for the current count. The serial landing `59d57a4` matched 24/24 and gained `BOOT-X86/serial` and `IRQ/ack` for 61/640. The queue candidate `f189778` matched 66/66. Run both [device controls](lanes.md#reviewing-a-lane) before reusing these implementations. The key-free `xv0-265dd17/lanes.bundle` below contains the donors under `lane/pci`. Extract only the claimed paths. Review the full diff against each new base.

**Product.** XSH code in `src` creates the VM, owns guest memory, enters the processors and handles every exit. No C runs on the host side. It boots the probe guest over PVH and the Linux protocol, Linux 6.1 and Asterinas. The x86 boot tests cover one, two and four processors. Unsupported operations refuse explicitly. The campaign uses XSH master at `07c42cdad` (release `release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb`), pinned in [runtime.json](../conformance/runtime.json); it carries the KVM operations, `SharedMap.load_u16`/`store_u16` (XSH-730), VM-owned guest-memory registrations (XSH-731), the Crabc 9e3b3d6c sysroot lock (#1824), the release `crabc-sysroot-receipts.json` receipts (SHA-256 `8373423b…`, 672425 bytes) with `--build-info` (#1828), the `darwin` Hypervisor.framework module (#1899) and the fail-closed test fix (#1908); after that pin it adds the recursive native compiler (#1944, XSH-777, with the residual-frame and recursive-enum changes #1948, #1940), the stream field fact fix (#1946, XSH-784), the clone/drop memory traffic reductions (#1943, XSH-778) and the xsht impact/checker qualification (#1947, #1949). The Apple Silicon host pins the unsigned aarch64-apple-darwin release asset (`hosts.darwin-arm64`, SHA-256 `4b0022dd…`), which the evaluator verifies and ad-hoc signs with the hypervisor entitlement at use; the signed copy's digest is derived evidence, never the pin. The release workflow links it against the Crabc sysroot (`XSH_LIBC=crabc`, `dev/crabc.lock` at Crabc `release-9e3b3d6c`, x86_64 archive `f71ca9c5…`), and [crabc.json](../conformance/crabc.json) records the locked archive and libc.a member receipts, so `ABI/crabc-runtime` and `PROVENANCE/sysroot` grade that binary.

**Separate runtime check.** With the pinned harness, the Crabc-linked `36f449daa` binary from Upstream follow-up matched all 26 `host boot-x86` plays on `ee4a274` and all 56 `host boot-x86 serial-irq memory-queue` plays on `f189778`. To repeat on Threadripper, verify both digests, set RUNTIME to the alternate binary and XSH_MODULE_PATH to the absolute campaign `conformance/lib` and `conformance` directories. From a clean checkout at `f189778` use the pinned XSH to run `~/.local/state/xvmm/xv1-threadripper/evidence/xcheck.xsh -- . host boot-x86 serial-irq memory-queue` under a 1536 MiB qualification admission with 256 processes and a 150-second timeout. No alternate-runtime score or pin change.

**Evaluator.** 401 of the 640 IDs have a frozen transcript in [expected.json](../conformance/expected.json): 223 of 223 `L-X86`, all 52 `U` and 126 of 178 `M-ARM`. Most come from Firecracker v1.19.0, the rest from the parity contract in [contract.json](../conformance/contract.json). The first ratchet went from 14 to 56 native IDs. The CONSUMER cases run the unchanged pinned Laputa harness. `cold-linux` and `linux-trust` use different backends. `linux-restore` now requires a serial barrier in the source and a separate continuation witness from each restored guest. `linux-isolation` checks the harness assertions about identity, memory and disks. The six `CONSUMER/asterinas-*` cases run the Asterinas guest tests Laputa added in `7c314c13` (`asterinas_trust_guest.xsh`, `asterinas_barrier.xsh`, `asterinas_parent_death.xsh`): `asterinas-trust` and `asterinas-barrier` run its journal and barrier proofs, `asterinas-restore` and `asterinas-isolation` share its restore test and grade the serial barrier and disk witnesses, `asterinas-cache` runs its eight barrier key tests plus the reuse proof, and `asterinas-cleanup` kills the harness. The `L-ARM` family stays blocked on Linux arm64 KVM hardware. The `M-ARM` family runs on the Apple Silicon Hypervisor.framework backend: 126 of its 178 IDs have a frozen transcript and grade as native on the darwin-arm64 host (ABI, CFG, BOOT-ARM, API, IRQ, PROVENANCE candidate checks, NET, BLK, VQ, RAM, VSOCK); the remaining 52 stay blocked on snapshots (28 SNAP, the five API snapshot cases `create`, `load`, `override`, `refuse-uffd`, `refuse-external-state`, and VSOCK/snapshot-disconnect), the Linux-only confinement cases (13 SEC), `API/refuse-nested` (x86 CPUID probe operations), `API/refuse-pci` (no case script yet), and PROVENANCE runtime/exec-chain/sysroot.

**Scratch proof.** All twelve legacy approvals used one coordinator placeholder. Disregard them. The independently reviewed `861072c` epoch retained 82 IDs under evaluator `0eeb70d`. A DeepSeek worker resumed `5e64ba7` and the coordinator addressed independent review findings. The final API candidate `a289330` passed 144/144 focused plays and 10/10 quota plays. The controller accepted 46 new IDs, preserved every earlier ID and rejected the reverse comparison. Preflight passed there and in a fresh clone with a separate key-free store. This is provisional Threadripper evidence only.

The guest files are on both grading hosts in `~/.cache/xvmm/files-03fa460d1d8c3a1f`; the pinned runtimes are `runtime-f3a93bb7f20b83c7` on Threadripper and `runtime-4b0022dda40070cd` on sentry. `fixtures.xsh` makes the first. `laputa.xsh` builds `laputa.tar`; the Asterinas kernel, root image and initial disk come from Laputa's build `fc7228a63b40` in `.out/asterinas-firecracker/builds`. [fixtures.json](../conformance/fixtures.json) has their digests.

**Historical dry run.** The following paths refer only to the signed XV0 rehearsal. Leave the Mac transfer idle. Set each lane's own `.work/tmp` as its TMPDIR. Each scratch clone has its own local origin. Never publish its main or its signing key.

```sh
(
  set -eu
  unset XVMM_KVM_HOST
  scratch="$HOME/repos/laputa-systems/xvmm/.work/tmp"
  export XVMM_STATE="$scratch/requal-state"
  test -d "$XVMM_STATE/store.git"
  cd "$scratch/requal"
  export TMPDIR="$PWD/.work/tmp"
  git rev-parse HEAD
  bootstrap/buildlib-tasks dev/lanes.xsh status
)
```

Compare the printed Git revision with the controller's main. A different head can be an ungraded proposal. Status describes the controller, never the readiness checkout. If the clone or store is absent, use the latest verified bundle below and report its state as historical. Do not initialize a store over existing evidence. Only the coordinator can verify live agent ownership from the session roster. Without that roster, inspect read-only and leave claims alone.

**Recovery.** `~/.local/state/xvmm/xv0-a289330` holds the verified key-free Git bundle `lanes.bundle` (API tip on `lane/api`), evaluator bundle, signed reviews and reftable store under `receipts/store.git`, and the replay logs. To verify in fresh scratch, clone the lanes bundle with `--branch lane/api`, exclude `.work/` locally, create a new private XVMM_STATE and copy the receipt store into it. Clone `evaluator.bundle` there as `trust` with `--branch main`. Run `bootstrap/buildlib-tasks dev/tasks.xsh run preflight` from the clone. This replays evidence without a signing key. Never overwrite live work or reuse this signer for XV1. The older private transfer archive in `~/.local/state/xvmm/xv0-5e64ba7` contains a scratch key and predates the verified checkpoint. Retire it with the dry run. Preserve the separate `scratch/ref` worktree and its `ref.patch` there.

**Upstream qualification.** XSH `89872fbf299b92950aa777394afd23b65504abce` built with Crabc `d783a6435c41f0878d7556039c93f2fdb12867ba` produced static PIE SHA-256 `4afa4b82d2d361e5c440e7b6b81c0cfc46879eba6ce560079a96707005bb4662`. The [Crabc witness](https://github.com/joshuarli/crabc/commit/791395f0ce311b1e7552cd7c25ffab3d5388c88f) covers clocks, descriptors and provider provenance. With the pinned evaluator harness, this binary ran `host boot-x86 api` on `a289330` and matched 67 L-X86 and seven U transcripts. Reproduce in the clean recovery clone using the pinned XSH to run the saved `xcheck.xsh` beside `conformance/units` with XSH_MODULE_PATH set to the evaluator's lib and conformance directories and RUNTIME set to the verified candidate. It uses `try.xsh` with the subject runtime supplied separately, keeping the harness and checker pinned. No score or pin change. The sealed Forge pair, both architectures and joint guest qualification are still outstanding.

**Upstream follow-up.** [XSH 36f449daa](https://github.com/laputa-systems/xsh/commit/36f449daa25588025879bb5f668b62ad1d86fc28) sends vCPU wakeups with tgkill restricted to the process's own thread group. The [Crabc repeat](https://github.com/joshuarli/crabc/blob/f0de26a666be7a834e9ad86541c34770058db605/docs/evidence/xsh-xvmm-89872fbf.md#process-scoped-kvm-wakeups) records both distribution digests, the host witness and 18/18 native tests. This local build omitted XSH_SOURCE_REVISION. Verify XSH SHA-256 `62e7d9c74d9fcb696af19acd791809eb8f06e095b85989c06226db550fd23dd0` before comparing bytes. On `1e7632d` with the saved confinement patch it matched 25/25 diagnostic plays using `confinement confinement confinement API/get-machine BOOT-X86/smp2 BOOT-X86/smp4 IRQ/pause-wakeup`. Keep the filter and pin intact. On `b028f5f`, `crabc-193.log` records 191 matches, a runtime identity refusal and a timeout in `CFG/warning-level`. Ten isolated repeats matched. Preserve the first result. These alternate-runtime plays cannot earn credit.

**XV0 checkpoint.** The fresh XV0 rehearsal at `8a5d391e1ebc58e51321fc43bd154a69fb2b9f7d` passed signed preflight with **216/640** under independently reviewed evaluator `cfa730b1ce8a27e1408f4eba93e5e07f01e7e10f`. Restore `~/.local/state/xvmm/xv0-8a5d391` with `--branch main` for both bundles. A fresh restore passed preflight without a signing key. The new signer approved only this evaluator and the reviewed PCI landing. Preserve it separately from the original dry run. No trial key or approval transfers to XV1.

The original `swarm` and `swarm-state` pair remains at `c44289c5d625cb30e2e8719d11230687edb4e6c3` under evaluator `977a646849712de491cff818a5ddfd5a46d948fd`. Its key-free checkpoint `~/.local/state/xvmm/xv0-c44289c` predates the snapshot claim. Use that checkpoint for the confinement patch, earlier lane branches and upstream diagnostics. The original controller owns the parked snapshot claim. Never use a restored claim to displace a live owner. Both controllers counted the same 165 L-X86 and 51 provisional U IDs.

| Reviewed change | Focused plays | New IDs | Retained total |
| --- | ---: | ---: | ---: |
| Block `cdf2c97` | 156/156 | 53 | 181 |
| Network `b028f5f` | 33/33 | 12 | 193 |
| Vsock `86ac5fb` | 27/27 | 12 | 205 |
| PCI `c44289c` | 33/33 | 11 | 216 |

Each landing passed signed preflight. Shared epochs `5bc072a` and `ad46e52` retained all 205 IDs before PCI landed. The first carried device data and state through port reads and preserved signed MSI addresses. The second scheduled ready queues on activation. PCI reset now clears work and closes live connections after FAILED and NEEDS_RESET. In the first epoch the alternate Crabc-linked subject matched 204/205. Only `PROVENANCE/runtime` refused it. See `crabc-205.log` and `retained-86a` in `xv0-c44289c`.

**Lane ownership.** The table describes the original `swarm` clone. From its root run `git worktree list`, then `git -C .work/wt/UNIT status -sb` and `subagent-bridge scope-check --lane ID` for each lane below. Match the listed native task to the live session roster. Scope checks verify paths, not liveness. Never treat a missing session, a review checkout or a dirty tree as permission to take over. Preserve the tip and diff separately before reassignment. If ownership is uncertain, use a fresh isolated copy of the last checkpoint and leave the original alone.

| Native task | Last scope ID | Last handoff |
| --- | --- | --- |
| block | usrn_c4883fdc-1b57-4dee-9a90-c92bf244fd64 | Returned clean at `442ce3d`. Rebased onto the drive ownership fixes and accepted as `cdf2c97`. |
| vsock_final | usrn_5fc6ec40-5a04-4da3-a117-b4ad0ec71296 | Accepted `86ac5fb` after two rejected reviews. Includes credit recovery, pending data ownership and cancelled CONNECT handling. |
| net | usrn_5a142ac4-9e4f-4a25-989c-f2c4e128b43d | Accepted `b028f5f` after correcting terminal TAP events and exhausted merged receive chains. |
| pci_trial | usrn_de57161c-20e7-43e7-8f09-96b6e67c8a7f | Returned `fbeb7da`, rebased to `c44289c` and accepted after reset and activation fixes. |
| snapshot_trial | usrn_9bfc195b-3e03-45e4-a192-e91ffe0eefc2 | Returned clean at `c44289c`. The controller remembers this claim. Publication and device ownership require shared contracts. |
| filter_expert | usrn_8cb0fc27-5f13-496c-9aa8-a72670729b12 | Parked dirty at `1e7632d` after three attempts. The pinned runtime issued tkill during SEC/no-new-privs. Preserve the filter until a qualified runtime can replace that pin. |

Scope IDs describe the workers' revisions. For stale bases compare `git range-diff OLD_BASE..OLD_HEAD NEW_BASE..NEW_HEAD` and verify current ownership before registering a fresh scope. A read-only scout must avoid `review UNIT` because it can rebase the lane. The API checkpoint remains the first independent preflight proof. `~/.local/state/xvmm/xv0-before-vq` preserves the earlier proposals, patches, receipts and evaluator. Apply patches only on their original tips.

**Evaluator and recovery evidence.** The independent review of evaluator `977a646` verified that all 267 frozen IDs remain and 266 records are identical. The owner-approved exception [retains the original Firecracker result](../conformance/reference-failure.json). Only the used length and status change for the truncated header in `L-X86:VQ/malformed`. A discarded-read mutant failed the added I/O control with SIGSYS. No reference failure counts as a pass.

The controller rejected `07da1ff` during overlapping case batches. `CFG/missing` missed its process deadline and `BOOT-X86/asterinas` missed its boot marker. The original report and ten consecutive passing isolated repeats on that head are under `~/.local/state/xvmm/xv0-drive-rejection`. Serialize qualification batches. The reviewed `431d58b` full grade retained all 128 IDs unchanged. Host contention is a plausible cause, not proven. Keep the deadlines and first observations.

**Inventory review.** Three independent readers compared all 23 replay nominations against Firecracker `2877ca690fcb45557ec9322bd5cca36a5883d941`, the frozen probes and the pinned x86 collection. None establishes every original assertion across its variants. Keep all 87 selected nodes open. The table uses [inventory](../conformance/upstream.tsv) and [collection](../conformance/pytest-x86_64.txt) line numbers. Recheck by matching each function to its parameterized nodes and comparing the upstream assertion with the named case and its transcript. Keep the PCI off/on variants distinct. No ARM equivalence follows.

| Inventory | Collection | Missing upstream evidence |
| --- | --- | --- |
| 14, 15, 19 | 755–758, 767–768 | Root filesystem and PVH startup log, machine PATCH and boundary matrix, final configuration, TAP and MMDS rejection reasons |
| 21, 25, 31 | 773–774, 783–786, 803–804 | API version before and after boot versus binary and Cargo, backend and rate limiter matrix, deprecated CPU template header and logs |
| 61, 64 | 988–991, 1000–1001 | Missing-field failure logs and live process without an API thread |
| 134 | 1404–1411 | Guest flush count and stderr across Sync/Async and inline/threaded |
| 232, 234, 236 | 2006–2007, 2012–2013, 2022–2023 | Initial state, repeated transitions, SSH and paused network inactivity, queued RX and notification logs on restore |
| 237–239 | 2024–2026 | Linux BAR relocation, empty destination, original queue count, 256 GiB rejection and logs, stale mapping immediately after restore |
| 240–242 | 2027–2046 | Linux enumeration on boot and restore, no-ACPI variants, all eight immutable queue fields including high words |
| 271 | 2280–2295 | Four-vCPU Linux reboot, huge-page and kernel combinations, exit deadline, metrics and zero seccomp faults |
| 283, 293 | 2427–2428, 2483–2484 | Running snapshot creation refusal reason, simultaneous root and scratch overrides at load with immediate resume |
| 325, 415 | 2749–2756, 3719–3720 | Both initiators, 50 concurrent 1 MiB echoes and metrics across kernels, complete per-thread filter evidence on Linux |

**Snapshot stop.** The first `SNAP/create` trial failed before the API socket appeared. A coordinator replay found the memory file absent. On `c44289c`, `bootstrap/buildlib-tasks conformance/case.xsh L-X86:SNAP/crash` returned 0/1 with “cannot establish prior snapshot”. No interruption was reached. Creation and load still return Unsupported. The crash test hashes two regular files immediately after killing the monitor. Two consecutive renames cannot guarantee old-or-new replacement of both names. The owner adopted the [native single-publication contract](snapshot-publication.md). Independent review accepted the slot, generation and explicit resume departure. Preserve the parked claim and two-path results. Review and freeze the native crash matrix in a new epoch before counting that ID. The [readiness branch](https://github.com/laputa-systems/xvmm/tree/d3e6a90) holds host-only codec trials. Requalify those in XV1.12. The owner approved a reviewed evaluator epoch for the legacy two-file path: `L-X86:PCI/bar-snapshot` gives each capture round distinct snapshot names with an unchanged transcript, so the legacy create's refusal to replace an existing pair (`docs/lanes.md`) keeps that case while `tests/host/snapshot.xsh` holds the refusal as a positive control. The refusal stays. A later reviewed evaluator epoch froze a 31-line native matrix for `L-X86:SNAP/crash` (two paused sources, native create/load/GET with generation preconditions, held old reader, damaged and mixed images, racing writers, injected publication faults at each staged boundary and modeled durable restart); the native single-publication implementation lands on it as a unit landing with 37/37 snapshot cases. That case is a model of durable outcomes where no crash-atomic filesystem is available; the legacy two-file results stay preserved separately.

**Requalification.** The fresh controller started at `ae8addf` from the pre-PCI revision with `88cb8f8` and `3d91816`. Every task must provide a single nonempty status field. KVM register writes must be complete before XSH can zero-pad inputs. Both runtimes transferred a register nonce between stopped VMs using [the host probe](architecture.md#trusted-abi-probes). This does not establish guest resume. All 205 pre-PCI IDs matched. An independent reviewer rejected the preserved PCI implementation on partial port and BAR writes. At `8a5d391` the historical controls and 33 focused plays passed, but a new [PCI subword probe](lanes.md#reviewing-a-lane) exposed incorrect MMIO byte reads.

The controller rejected its first full grade on `L-X86:CFG/id`. The shared runner kept the ID but discarded the failing transcript. The cause is unknown. Preserve `~/.local/state/xvmm/xv0-pci-rejection` including the original rejection, candidate bundle, ten passing isolated repeats and full verifier replay. The unchanged candidate then passed a separate full controller grade, adding 11 IDs with no loss. Compare `retained-new` with the earlier `retained-c44` as sorted sets. No threshold or reference changed. The separate 25-play Crabc diagnostic also passed with the stronger status check and parked filter.

**Codex rehearsal.** The worker at `265dd17` repaired the older PCI donor after independent review. Both monitors matched the subword guest and 33/33 focused plays matched. The 12-way controller rejected the landing on `CFG/api-sock`. Ten isolated repeats passed. The baseline also missed four CFG deadlines once and matched 40/40 isolated repeats. The cause remains uncertain. Six concurrent plays under the XV1 evaluator reproduced the exact 216 IDs in a separate full verification without changing any deadline. This grants no landing. Preserve `~/.local/state/xvmm/xv0-265dd17` with the rejection, logs, six-way report and `lanes.bundle` branch `lane/pci`. Use this donor for path-limited requalification. Do not resume the scratch claim.

**Next, in order.**

1. Check live status and the matching worktree, then take the first incomplete eligible unit in Sequence. Host and boot paths already include code. Let the fresh grade decide what remains. Compare a preserved unit against main before applying its path-limited diff. Run its cases three times and the applicable host controls. Stop if a shared contract changes. Keep `API/refuse-uffd` and `API/refuse-external-state` under snapshot and require successful setup. Keep `SEC/allowed` under integration.
2. Use native Codex with `USR_DELEGATION=native`, the current usr tier pins and registered scopes. Serialize full grades under agent-admit. Check the candidate's exact base, scope, focused plays and independent review before signing. Use the shared controller to land and publish. Preserve the first failure. Treat a denied admission as a capacity stop.
3. Keep the scratch and real histories separate. Prioritize requalification in sequence. Confinement requires verified process-scoped vCPU wakeups on the pinned runtime and the complete seccomp policy. Integration needs the unchanged Laputa harness. Snapshot and runtime work continue independently of campaign opening.

**Known limits.** `BOOT-X86/shutdown` ends with 0 instead of 1 about once in fifty runs of Firecracker. Preserve divergent results as reference failures. Laputa's harness gives a monitor about half a second for its API socket although it reports five. The revised evaluator retains the first failure. The jail grants /dev/shm, because guest memory starts as an unlinked file there. The signing key is readable by the account that runs the agents, so it separates roles but does not stop a hostile one. An XSH compiler defect with a spliced inline `collect` still needs a report. Its reproduction is `.work/tmp/t_f.xsh`.

**Owner decisions for resumption.** The owner authorized progressive main landings after the reviewed XV0 ratchet and preflight. Start with L-X86 and U, one unit at a time in dependency order. Freeze every applicable ID for that unit before opening it. Reuse useful scratch implementations from the preserved history on fresh unit branches based on main. Independently review each exact candidate and requalify against the frozen evaluator before any credit. Never import scratch approvals or merge the scratch tree wholesale. Threadripper alone may earn provisional U progress. Milestone qualification still requires U on all three hosts. Keep both ARM profiles and all 640 IDs required. Performance stays closed.

- Keep the campaign runtime pinned while `laputa-systems/xsh` branch `qualify/xvmm-kvm` and `joshuarli/crabc` branch `qualify/xvmm-runtime` follow their own qualification processes. No release, CI changes or deployment. A new candidate needs reviewed provenance and a separate evaluator epoch.
- Rejected owner option: partial confinement without process-scoped wakeups. A filter for a runtime that issues bare `tkill` would have to allow its wakeup (or install only for some profiles), leaving signals to arbitrary thread ids allowed. The owner rejected that compromise on 2026-12-29: there is little reason to weaken the security model now that the upstream runtime is converging. Confinement stays gated on the complete seccomp policy with process-scoped vCPU wakeups; no filter installs with unrestricted signal targets.
- Require pinned Laputa harness coverage for each Asterinas consumer ID. Keep all six blocked until that coverage exists and can be frozen in a reviewed epoch.
- One Laputa test may support multiple IDs only with distinct observable evidence for each. Check restore and isolation separately before crediting both. If the harness cannot distinguish them, block the unsupported claim and fix the mapping in a reviewed epoch.


### CTRS consumer dogfooding (2027-01-01)

Owner direction: XVMM is the fleet's strategic owned microVM substrate, with
Firecracker parity as the initial correctness milestone and Smolvm/libkrun as
independent references for later consumer-driven machine functionality. CTRS
is the first container-engine consumer; usr disposable workers are the next
named consumer. Do not build a second container engine, daemon, scheduler,
registry or VM management layer in XVMM. Keep XSH-native VMM ownership and
the shared Buildlib supervision contract.

The [CTRS trial record](https://github.com/joshuarli/ctrs/blob/2db2ca8b8eb515a7d91d8730d5660b3ed393bc05/docs/evidence/xvmm-guest.md)
reports actual ctrs-init Hello/ping/shutdown and stock Docker pull/run/cache
reuse on Threadripper x86-64 KVM (PCI) and Apple Silicon HVF using XVMM
`dead7be7e630820ab3add6d8c154526e9a8b0ed2`. Two sequential stopped-disk
APFS branches compiled usr's su-exec offline and wrote independent cache
values. These are trusted disposable diagnostic witnesses, not accepted
XV1 IDs, security evidence, concurrent-worker evidence, memory checkpoints,
or production qualification. The disk was unjournaled, the fixture kernel
was not the production CTRS kernel, and x86 needed an opt-in reset
workaround. CTRS's [staged-workspace work](https://github.com/joshuarli/ctrs/blob/2db2ca8b8eb515a7d91d8730d5660b3ed393bc05/docs/roadmap.md#staged-workspaces-and-xvmm-2027-01-01)
is independently owned there; normal Docker binds and VZ remain unchanged.

**P1 consumer witness, alongside XV1:** Reproduce with pinned CTRS, XVMM,
runtime, kernel, guest artifacts and image identities on admitted private
KVM/HVF instances. Use a journaled guest disk with a qualified CTRS kernel,
correct capacity accounting for sparse disks, the existing CTRS protocol
over vsock, and ordinary clean power-off on x86 without relying on reset as
a durability guarantee. Prove restart, interrupted shutdown, parent death,
device/stream cleanup and independent persistent data; test failure and
resource limits. File producer defects against the existing XV1 boot, block,
vsock, lifecycle or security unit that owns the cause; CTRS owns its guest
kernel/configuration, archive/staging semantics, engine protocol and client
fixtures. Keep the controller's admitted 640 IDs, frozen evaluator, signed
review, preflight and current sequence intact. Consumer trials may guide
eligible fixes; adding scored consumer IDs requires a separately reviewed
epoch, and a consumer pass cannot substitute for a required profile or
release gate. No performance campaign opens.

**P2 trusted worker witness:** after the disposable CTRS recovery contract
passes, reproduce a pinned real fleet build/test workload on independent
prepared disk branches, including concurrent workers within admission
limits, immutable base, separate caches, read-only staged inputs, explicit
artifact publication, cancellation, cleanup, and denied network paths.
Prefer stopped-disk cloning to live memory checkpoints until an actual
consumer needs the latter. Coordinate with Buildlib's shared VM supervisor;
derive backend/lifecycle interfaces from working consumers, not speculative
abstraction. Reuse XV2.1–4 for later checkpoint, branch, guest command and
image work only after their existing XV1 prerequisites. No portable
checkpoint/live migration/S3/GUI work without a named consumer and approved
scope.

**Promotion boundary:** experimental, trusted, credential-free private
guests only. No default switch, production data, untrusted agents,
relaxed seccomp/sandbox policy, or deployment. Native Linux CTRS and macOS
VZ remain incumbents; existing Smolvm/libkrun holds and macOS qualification
holds remain. Full required parity, independent isolation/security review,
consumer correctness/recovery and explicit owner rollout approval precede
production replacement. A missing Linux ARM64 host or incomplete HVF
isolation remains a blocker, not a waived requirement.

## Charter

- The product is an XSH-native microVM monitor, not an XSH wrapper around Firecracker, libkrun, QEMU or BloodVM. Those are independent references only. One unprivileged process per VM, no privileged daemon, no guest-facing host pointers, no general-purpose machine emulation. No hidden delegation in the admitted subject.
- Use fleet buildlib, xsht, usr/orchestrate, agent-admit, reference-parity, hillclimb-preflight and hillclimb. Use the shared pinned hillclimb distribution and existing worktree leases, not a new scheduler. One coordinator owns shared contracts, evaluator, corpus, locks and integration; one writer per overlapping module; disjoint worktrees at .work/wt/<lane>. Conventional Commits with workstream scope and item ID in body.
- **Global correctness before optimization.** No product performance gates, tuning, profiling campaign, performance-only refactors or performance-driven donor selection until every admitted required case in all required profiles is independently native-green, with no unsupported, incorrect, blocked, delegated, missing or unverified required cases and no unresolved correctness/security debt. Incidental baseline timings are informational only. Bounded resources, cancellation and safe evaluator execution remain correctness obligations. Use the same policy for subsequent parity campaigns; performance work only on a frozen qualified surface.
- Preserve exact accepted case IDs, not totals. Protected controller worktree holds pinned reference, corpus, evaluator, normalization, profiles and baseline; workers cannot edit those. Never grade a wrapper, fixture recognition, altered input or unexecuted guest. Keep all failures and raw evidence attributable to exact candidate and reference commits, runtime/sysroot, machine, kernel, CPU, KVM capabilities, fixtures and evaluator digest. Reference failure is not a pass. Fix a repeated defect class with a regression or structural check.
- Coordinator chooses regressions/false successes first, then shared blockers, then ready units by downstream fan-out and outstanding required IDs, tie-break by stable unit ID. Two attempts without progress trigger diagnosis/escalation; third parks with repro, branch and retry condition. Full sweep after shared changes, every ten landings and at gates. Independent fresh-context review and owner checkpoint at XV0/XV1/XV2/XV3/XV4 closure; owner may explicitly preauthorize next milestone. Do not auto-promote a sandbox.
- Run only in admitted, disposable workspaces on authorized hosts, with explicit CPU/memory/disk/time budgets and cancellation/reaping. Never modify host firewall/sysctl, mount host secrets, request remote access, install privileged services, or change other repositories/deployments without separate authority. Missing hardware is a blocked required profile, not a skip. Execute hostile-input tests in isolated disposable test hosts with no real credentials. No untrusted workloads until independent security review and explicit rollout authorization.
- Make each implementation landing independently reviewable; use test-pyramid and ultrareview, close P1/P2 findings. Baseline transitions are machine-produced and committed with accepted change; scope changes require separate reviewed epoch. Keep this Status current in place, not an appended diary.

## Sequence

Use [the buildlib launcher](../bootstrap/README.md) with `dev/tasks.xsh run TASK` for check, abi-probe, oracle and preflight. [lanes.md](lanes.md) has the campaign commands; `campaign unit X` below means its unit X. The commands from XV2 on are planned. The coordinator runs all probes. Only read-only preflight and standards review may proceed before the XV0 checkpoint. Each unit is S/M/L; split L into disjoint small cases before dispatch, never split shared ownership. All required closing IDs and exact upstream test IDs/fixtures are frozen by the controller before the applicable work starts; no self-selected completion sets. The seed family IDs in docs/parity.md are mandatory minima, not a claimed enumerated denominator.

| ID | Size | Owner paths (proposed) | Needs | Acceptance command / outcome |
| --- | --- | --- | --- | --- |
| XV0.1 | M | bootstrap/, sources.lock.json, dev/tasks.xsh | none | tasks check: pinned tool receipts, reproducible offline recheck, no ambient dependency |
| XV0.2 | M | src/host/, native/abi/, tests/host/ | XV0.1 | tasks abi-probe: real x86 KVM create/map/run/exit/cleanup, arm64 KVM and HVF witness on target hosts; ABI layouts checked against pinned headers; reject missing caps |
| XV0.3 | M | conformance/, dev/campaign.xsh, dev/hillclimb.xsh | XV0.1 | tasks oracle: inventory consumer calls and upstream cases, pin binaries/fixtures, run unchanged oracle, freeze applicable IDs and record actual baseline/timings; controls detect wrong/missing/hung/delegated cases, regression and pre-existing debt |
| XV0.4 | S | shared src/contracts/, docs/architecture.md updates, controller only | XV0.2, XV0.3 | tasks preflight: real first native case ratchet, reject regression, independent scout dry run; owner checkpoint |
| XV1.1 | S | src/host/ | XV0 gate | campaign unit host: VM, memory and processor lifetimes, exits, stop and refusals |
| XV1.2 | M | src/boot/x86/ | XV0 gate | campaign unit boot-x86: PVH and Linux boot protocols, memory map, ACPI tables for several processors, refused images |
| XV1.3 | S | src/devices/serial/, src/devices/irq/ | XV0 gate | campaign unit serial-irq: serial registers and input, interrupt delivery and acknowledgement |
| XV1.4 | M | src/memory/, src/virtio/queue/ | XV0 gate | campaign unit memory-queue: checked guest addresses, malformed chains, ordering, notification and reset |
| XV1.5 | M | src/api/ | XV0 gate | campaign unit api: arguments, configuration and HTTP state and errors |
| XV1.6 | M | src/snapshot/state/format.xsh | XV0 gate | campaign unit state: versioned bounded state format that refuses incompatible, unknown and malformed state |
| XV1.7 | M | src/security/, native/security/ | XV1.5 | campaign unit confinement: jail, privilege drop, limits and the per-thread system call filter |
| XV1.8 | L | src/devices/block/, src/virtio/mmio/ | XV1.4, XV1.5 | campaign unit block: MMIO transport and block device with disk byte witnesses |
| XV1.9 | M | src/devices/net/ | XV1.4, XV1.5 | campaign unit net: an explicitly provisioned TAP, off by default; packets, filters, reset and refusals |
| XV1.10 | M | src/devices/vsock/ | XV1.4, XV1.5 | campaign unit vsock: connections both ways, streams, reset and backpressure |
| XV1.11 | M | src/virtio/pci/ | XV1.8 | campaign unit pci: enumeration, BAR, MSI-X, queue and disk effects with the pinned caller flags |
| XV1.12 | L | src/snapshot/control/, src/snapshot/store/, src/snapshot/state/capture.xsh | XV1.6, XV1.8–11 | campaign unit snapshot: pause, create, load, drive override, resume, clones and durable native slot publication with separately retained compatibility evidence |
| XV1.13 | M | src/lifecycle/, src/main.xsh | XV1.1–3, XV1.7, XV1.12 | campaign unit integration: cancellation, shutdown and the unchanged pinned Laputa consumer with Linux and Asterinas guests |
| XV1.14 | M | native/runtime/ | XV1.13, reviewed runtime release | campaign unit qualification: provenance of every process and file, and the crabc runtime |
| XV1.15 | L | src/boot/arm64/, src/platform/arm64/ | XV1.13, Linux arm64 host | campaign unit arm64-kvm: every admitted case on Linux arm64 |
| XV1.16 | L | src/platform/hvf/ | XV1.13, runtime HVF operations | campaign unit arm64-hvf: every admitted case on Apple Silicon |
| XV1.17 | M | conformance/, controller | XV1.1–16 | tasks qualify-correctness: full frozen corpus, negative controls, native identity, security review, no debt; stop for owner |
| XV2.1 | M | src/checkpoint/, tests/checkpoint/ | XV1 gate, XV2 frozen corpus | campaign unit checkpoint: versioned manifest with exact CPU/device/image/runtime identity, durable generation DAG and integrity |
| XV2.2 | M | src/branch/, tests/branch/ | XV2.1 | campaign unit branch: pause/checkpoint/restore/rewind/branch, independent disks/RAM and crash recovery; no guest secrets in reusable templates |
| XV2.3 | M | src/agent/, tests/agent/ | XV1 gate | campaign unit agent: XSH guest exec/stdin/out/exit/cancel protocol, no host execution, policy and reset; integrate sandbox-runtime via adapter fixture |
| XV2.4 | M | src/image/, tests/image/ | XV1 gate | campaign unit images: buildlib/Laputa immutable image manifest and raw disk/initramfs inputs; OCI via existing fleet registry/build facilities, no new registry |
| XV2.5 | M | conformance/qualification/, controller | XV2.2–4 | tasks qualify-branch: all new and retained IDs, independent review and owner checkpoint |
| XV3.1 | M | dev/experiments/, bench/, controller | XV1 gate; XV2 gate if branch work opened | tasks perf-baseline: pinned experiment definitions, interleaved paired bare-metal reference/candidate, variance and hardware receipts |
| XV3.2 | L | candidate-owned hot paths only | XV3.1 | tasks experiment: prove each candidate against unchanged correctness/security gate plus frozen performance objective, retain rejects |
| XV3.3 | M | conformance/qualification/, controller | XV3.2 | tasks qualify-release: rerun native gates, perf profiles, independent review and explicit owner release/rollout checkpoint |
| XV4.1 | M | conformance/asterinas/, docs/architecture.md | XV1 gate | tasks asterinas-guest: pinned current Laputa cohorts already in XV1; extend with full native XSH corpus and 10 recovery rounds, distinguish guest defects |
| XV4.2 | M | src/host/asterinas/, native/abi/ (serial with other host ABI edits) | XV4.1 | tasks asterinas-host-probe: actual kernel virtualization capability inventory and minimal run/exit witness; explicit blocked if unavailable |
| XV4.3 | L | src/host/asterinas/, tests/host/asterinas/ | XV4.2 + new owner-approved host profile | tasks qualify-asterinas-host: complete new host ABI and isolation profile, independent review; never claim host support from guest evidence |

XV0.2 and XV0.3 can proceed independently after bootstrap; coordinator owns contracts. The controller opens a unit only when every unit it needs has all its IDs native. So each unit holds only IDs that its own paths can earn, IDs that cross units sit in the last unit they need, and no x86 unit waits for `arm64-kvm`, `arm64-hvf` or the crabc runtime in `qualification`. The coordinator owns `src/lifecycle/` and `src/main.xsh` until `integration` opens, and fixes a shared interface there in a new epoch. XV2 and XV4 correctness work may interleave only after XV1 closes and their applicable new scope is frozen; no XV3 optimization while newly admitted parity is incomplete. Asterinas host work is deliberately contingent on a real virtualization ABI, not speculative kernel work. At any gate park missing required evidence; owner decides whether to fund the environment, not silently narrow the corpus.

## XV0 — Fleet-native foundation and qualified hillclimb

**Goal/state:** The XV0 x86 machinery gate passed. It covers the trusted boot witness, frozen evaluator, independent signed gain, reverse rejection and clean recovery. Hardware and upstream qualifications remain open by profile.

**Decisions:** Owner: XSH-native, buildlib/crabc from day one, correctness/security then performance. Prescribed: start with the already-consumed Firecracker v1.19.0 x86_64 Linux profile; required secondary Linux arm64 and macOS arm64 profiles from initial platform scope; macOS HVF uses its own native ABI and system libc, not crabc. Buildlib handles dependency acquisition, sysroots, task execution, packaging and hardening; no apk/Homebrew requirement for the product. Pin the actual source/artifact revisions in docs/architecture.md; materialize checked lock files before running. Crabc's x86 ABI is explicitly in development: bring up checked low-level boundary against its pinned artifact immediately; known missing calls become upstream blockers with minimal reproducer. A locked musl comparison/bring-up profile may prove host plumbing only; it is not the qualified crabc product and cannot increment that profile's score. No ambient libc fallback. No new Rust framework. If XSH cannot express needed ABI operations (mmap, ioctl, atomics, signals, guest-memory views, threads/HVF), the coordinator proves the gap with xsht api and actual tiny witnesses, requests generic XSH/Crabc support upstream and permits only a narrow typed audited native shim temporarily. Do not put device logic, boot policy, snapshots or lifecycle in that shim. No arbitrary FFI exposed to guests. A compiled XSH runtime is an acceptable explicit dependency; prove actual loaded code and sysroot rather than claiming all-machine-code XSH. Delegated: choose simplest supported scheduler/threading implementation at the pinned runtime; no alternate VMM.

**Baseline.** Status distinguishes the live controller and historical counts. The 640 IDs include 223 L-X86, 187 parked L-ARM, 178 M-ARM and 52 U. U requires all three hosts. After substituting the upstream directory prefix for `./`, confirm the first column of the [inventory](../conformance/upstream.tsv) from the [pinned integration tree](https://github.com/firecracker-microvm/firecracker/tree/2877ca690fcb45557ec9322bd5cca36a5883d941/tests/integration_tests) with `rg -o --no-heading --no-line-number '^def (test_\w+)\(' --replace '$1' . | LC_ALL=C sort`. Independently check pytest collection before freezing. The 23 replay nominations, 118 adaptations, 30 explicit refusals, 223 proposed exclusions and 46 deferrals need review. The offline controller check median measured for 1bb2fa8 was 16.67 seconds on macOS arm64. The product loop is unmeasured.

**Linux x86 collection.** [The pytest list](../conformance/pytest-x86_64.txt) records all 3,771 variants across those 440 functions, including 738 marked `DESELECTED` by upstream. The controller checks both directions of the mapping by removing the parameter suffix and replacing `::` with `:`. A function's nominated disposition in the inventory still needs review for every variant. Collection grants no passing cases.

Reproduce with the integration tree above and `public.ecr.aws/firecracker/fcuvm@sha256:1bf95852d4d075099e743c56a3ce4ceecb50bde5922253d5e3b04423fb0b2700`. Verify [the raw files](../conformance/pytest-x86_64.sha256) from `s3://spec.ccfc.min/firecracker-ci/20261223-b7cee793f541-0/x86_64/` with `sha256sum -c`. Run `tools/setup-ci-artifacts.sh /srv/test_artifacts` on a disposable copy inside the offline container. From `tests`, run `pytest --collect-only -o addopts= -q integration_tests`. Add a pytest plugin with a `pytest_deselected(items)` hook printing `DESELECTED`, one space and each `item.nodeid` and repeat with `-s`. Keep the lines starting with `integration_tests/` or `DESELECTED integration_tests/` and sort with `LC_ALL=C sort`. Confirm the selected list matches the uninstrumented run. Never retain the generated SSH key.

**Proof boundary.** Use the admitted Threadripper checkout for `agent-admit --class qualification --memory-max 2G --pids-max 64 -- timeout 90 bootstrap/buildlib-tasks dev/tasks.xsh run oracle`. Use the same envelope with `abi-probe` on Apple Silicon. Run from private disposable scratch with a clean environment and no inherited credentials. Linux checks a 128-bit nonce, exact port sequence and halt against the same code in a PVH ELF booted by Firecracker with and without PCI. HVF checks HVC and a random 64-bit register. These probes do not cover untrusted code, worker binary provenance, cancellation of a running vCPU or product isolation. Park unexpected reference behavior as reference_failure pending independent review and owner resolution.

**Freeze.** The coordinator must bind each replay, adaptation and refusal row to exact pytest node IDs including parameter values, profile-qualified case ID, unit, fixture and oracle digests, host requirements, deadline, expected status, effect assertions and permitted normalization. Adapt only setup or platform differences with unchanged observable assertions. Refusals test explicit unsupported behavior on excluded features. Review every exclusion against the actual consumer and retain a reason. Unresolved rows and missing fixtures block their own credit and final qualification. Independently frozen units can proceed. An independent reviewer checks the mapping before the owner checkpoint.

**Integration.** Use the pinned distribution's tools/hillclimb/README.md and runner.xsh. Keep a dedicated coordinator-only reftable store. The trusted plan, verify and review adapters must cover the whole ledger. Verify effects, identity and process tree outside the subject without exposing the store. Require authenticated independent review binding base, head and controller. Use the runner's v1 score and review records. The coordinator must authenticate the reviewer and their exact base, head, controller and evidence digest outside the worker checkout before returning approved. `conformance/reviewers` holds the public key of the coordinator, who signs a review of another agent. Refuse missing, stale or self-authored evidence. Synthetic fixtures grant no approval. Recheck scope, dependency readiness, accepted IDs and changed callers after every landing.

**Acceptance:** XV0.1–4 commands in Sequence must execute, not merely exist. Freeze profile/case manifest and unit mapping with exact expected observable effects, fixture digest, oracle digest, per-case deadlines and negative controls. Start with a real minimal guest writing a unique serial nonce and exiting on both reference and candidate. Verify actual KVM/HVF create/run via host receipts; bogus constant output, wrong nonce, missing result, timeout, hidden reference execution and candidate identity substitution each fail. Record known red baseline and median loop time; demonstrate accepted improvement and rejected regression, pre-existing debt and a shared-interface consumer change. Independently run a scout-tier dry run of "resume the roadmap" against clean worktree; fix ambiguity before checkpoint.

**Needs environment:** x86_64 Linux KVM host (AMD first; Intel coverage required for broad x86 claim), arm64 Linux KVM and Apple Silicon HVF with entitlement; disposable isolation host; read-only/no-credential fixtures. Run tasks abi-probe, oracle, preflight on admitted hosts; no production guest/host alteration. No proof was run during planning.

**Execution boundary.** Owner authorized Threadripper for x86 KVM and isolated XSH and crabc branches for generic host capabilities on 2026-12-27. Keep XVMM pins unchanged pending review. No upstream merge, release, Laputa or usr edits. Other execution remains limited to repo-local code, fixtures, buildlib caches and authorized disposable processes. Report upstream blocker and exact proposed API, don't fork dependencies privately.

## XV1 — Native Firecracker consumer parity and isolation

**Goal/state:** authorized for requalified L-X86 and provisional U landings. A fleet-usable subset of Firecracker, with independently verified functional and security contracts. See [parity contract](parity.md) for mandatory families, exclusions and closure. Preserve existing Laputa boot/restore behavior before broad API coverage.

**Decisions:** Firecracker is the unchanged Linux behavioral oracle; firecracker-macos at `ba1c1af5` is the macOS behavioral reference and HVF implementation donor for M-ARM ([notes](firecracker-macos.md)); BloodVM is design donor and secondary differential witness only; QEMU is a guest/hardware cross-check, not production fallback; smolvm is a later lifecycle reference. API compatibility for admitted CLI/HTTP/config/state effects, not Firecracker state-file byte compatibility. XVMM snapshot is versioned and incompatible by default; reject Firecracker snapshot import explicitly. Rebuild cached barriers keyed by monitor binary/ABI and guest inputs. Linux x86 PVH + Linux direct boot, arm64 Linux direct boot, Apple Silicon HVF; virtio-mmio, bounded synchronous block, one serial console, IRQ/timer, opt-in TAP, vsock; x86 virtio PCI required by pinned Laputa system/firecracker.xsh lines 236–240, no UEFI or device passthrough. Freeze supported ranges from actual callers (at minimum 1/2/4 vCPU and 128/512/1024 MiB where host permits; single-vCPU corner, multiple disks and readonly drive). Preserve required config fields and errors; do not pretend every Firecracker endpoint is supported. Own native state format, cold-boot-only migration from Firecracker until new snapshots proven. Security contract independent of oracle: fail closed even if reference is permissive; record deliberate differences before freeze, never normalize away a security failure. Documented HVF deviation (2027-01-01): `M-ARM:ABI/registers` reads `CNTV_CTL_EL0` back as 4 on Apple Silicon, where Hypervisor.framework computes ISTATUS on every read with CVAL 0 and refuses `CNTHCTL_EL2` so the monitor cannot trap it, while Linux KVM masks ISTATUS with ENABLE clear and reads 0; `expected.json` carries the deterministic darwin-arm64 transcript under `hosts` and keeps 0 as the KVM contract value. Linux seccomp with arch and argument checks for applicable calls, no_new_privs, fd closure, confined path opens, nonroot VMM, namespaces/jailer/cgroups where profile requires. HVF has distinct confinement model: signed entitlement, scoped resources, host filesystem/network policy and explicit qualification, no fake seccomp equivalence. No hostile guest rollout.

**Baseline:** none for candidate. Laputa at pinned rev uses --api-sock, --id, boot-source, machine-config, drives/store, InstanceStart, pause, snapshot/create/load, drive override, resume, serial and cleanup; system/firecracker_barrier.xsh keys immutable barrier state by binary/kernel/initramfs/harness/memory/CPU/kernel/KVM parameters. Its existing Asterinas proof is a direct consumer, not a future speculation.

**Acceptance:** all XV1 tasks, 100% native required IDs in all applicable profiles; every supported success/error/state/side-effect scenario and security invariant; zero hidden fallback, correctness debt, unverified required evidence, unresolved P1/P2. Replay upstream cases where executable unchanged; freeze and justify any adaptation before work. Actual Laputa Linux and Asterinas boot, trust journal, restore and two-guest isolation; compare real transcripts, disk and cleanup. Independently review host unsafe boundary, parser/queue, state codec and policy; fuzz/property/mutation/fault tests and kernel/ABI witnesses. Record exact host/runtime/sysroot and native process identity. Independent security review required for gate, external audit before untrusted production use.

**Needs environment:** tasks qualify-correctness on all required hosts, with no credentials, real KVM/HVF, cgroup/namespace/jailer setup only on authorized disposable machines. Tests without actual hypervisor are useful but never hardware qualification. AMD and Intel Linux witnesses; actual arm64 KVM (nested not substitute for bare-metal performance); Apple Silicon HVF. If unavailable, stop before gate, not optional skip.

**Non-goals:** blanket Firecracker feature parity, cross-architecture migration, cross-VMM snapshots, arbitrary PCI/USB/GPU, full desktop emulation, Windows, nested virtualization, cloud provisioning or replacement of QEMU. Detailed exclusions in parity.md.

## XV2 — Branchable agent machines

**Goal/state:** planned, gated on XV1 and a new frozen correctness corpus. SmolVM inspires product semantics, not a runtime dependency. Checkpoint/branch machines for usr/xd/xfx and Laputa; standard XSH control API.

**Decisions:** own small versioned checkpoint format; borrow lineage and exact CPU contract ideas from smolvm's checkpoint FORMAT.md. Buildlib safe extraction, hash/manifest tooling and Laputa image production, existing OCI infrastructure, XSH guest agent. Initially stop-the-world checkpoint with independent copies and same compatible host class; actual disk/RAM/CPU/device consistency, reset network/entropy/time/identity on branch under an explicit policy; no persisted credentials or ambient secret forwarding. Copy-on-write implementation only after semantics are proven (or a simple correct private mapping if required for isolation, not tuned). No cross-host claim until tested on two hosts with compatibility contract. No package manager, smolvm CLI clone, Docker daemon, proprietary cloud service or credential proxy in first scope.

**Baseline:** no native branch/checkpoint implementation; smolvm checkpoint format versions 4/5, lineage and content-addressed store provide design examples. Freeze reference semantics and exact test IDs before dispatch, use smolvm unchanged where applicable plus reference-independent durability/isolation tests.

**Acceptance:** XV2 tasks and retained XV1 IDs all pass; parent/child/siblings isolated, checkpoint corruption/recovery, incompatible CPU/runtime refusal, concurrent branch/deletion and cancellation, process state restored, guest command exit/error/stdio preserved, no host escape, no secrets in reusable template. Owner checkpoint after independent review. Integration with usr/xd/xfx requires separate authorized changes; repo-local fixtures first.

**Needs environment:** tasks qualify-branch on authorized KVM/HVF hosts, crash injection on disposable scratch storage; two same-arch hosts for portable checkpoint extension (not part of initial same-host claim).

## XV3 — Performance hillclimb

**Goal/state:** parked until full admitted native correctness gate. No performance implementation, ranking or acceptance gate today.

**Decisions:** use usr experiment contract; freeze exact reference, workloads, machine/kernel/CPU/runtime/sysroot, samples, noise rules, constraints, metric and acceptance before candidates. First baseline native Linux cold launch to actual guest ready, checkpoint pause and total creation time, restore to useful work, concurrent clone density/PSS, CPU/IO/network/vsock, tail latency and failure rate. Measure macOS separately (no direct Firecracker comparison); compare smolvm only on equivalent workload and policy, separate orchestration costs. Bare-metal Threadripper/AMD and arm64 as available, Intel before generic claims, no shared-host tuning. Record paired interleaved A/B, at least 30 samples for latency and 5 independent rounds for density/throughput, medians/p95, raw samples and rejected noisy runs; benchmark host exclusively admitted. Freeze meaningful targets after baseline (first target non-regression against Firecracker on equivalent work, then Pareto improvements; no invented absolute latency promise). Prioritize sparse snapshots, huge-page restore, pre-copy dirty pages, working set restore, zero-copy scatter/gather, MMIO read optimization, batching and warm instances only after gate; measure pause vs total work, memory vs latency, CPU cost and workload realism. Do not optimize away security or change evaluator.

**Acceptance:** tasks perf-baseline, experiment and qualify-release; exact correctness and security gates pass on every accepted candidate; each improvement exceeds frozen noise threshold, respects all constraints, and independent reviewer checks raw samples. Stop for owner before rollout. 

**Needs environment:** bare-metal isolated KVM hardware, workload images and permission; no nested-only speed claims. Separate macOS HVF baseline. 

## XV4 — Asterinas as guest, then potentially host

**Goal/state:** planned for guest extension; host milestone conditional on actual kernel capability. XV1 already requires existing Asterinas guest cohort, so dogfood from earliest x86 boot.

**Decisions:** Asterinas guest is distinct from Asterinas host. Firecracker today uses the Linux KVM host ABI and can boot compatible non-Linux kernels; the Laputa fleet already boots its Asterinas fork via Firecracker PVH. Native guest compatibility first with existing kernel/image pins, then broader XSH and recovery coverage. For host, probe whether Asterinas exposes a KVM-like virtualization interface or other real virtualization mechanism; don't assume Linux ABI or that running a guest proves host virtualization. Prefer a narrow typed hypervisor backend and upstream generic ABI work, not embedding an emulator or putting VMM policy in the kernel. Crabc is the intended userspace runtime for compatible kernel ABI. Do not alter Asterinas kernel or integrate external kernel commits without explicit authority.

**Acceptance:** XV4.1 full native XSH corpus compared per ID with pinned Linux/Asterinas controls and ten recovery rounds; distinguish guest regression from monitor regression. XV4.2 executable capability/CPU/memory/run/exit proof or named blocked result. XV4.3 only after approved host profile and actual capabilities; same required functional and security cases on Asterinas host, no delegated Linux host execution counted. Independent review and checkpoint.

**Needs environment:** actual bootable Asterinas test host with hardware virtualization available and authorized kernel development, not merely running an Asterinas guest.

## Reference

- [Architecture and immutable source selections](architecture.md)
- [Parity contract and initial required case families](parity.md)
- [usr campaign-plan](https://github.com/joshuarli/usr/blob/bcdaf9a9a8549d3e973de6d0303ee477aa68d201/dotfiles/base/.agents/skills/campaign-plan/SKILL.md), [preflight procedure](https://github.com/joshuarli/usr/blob/bcdaf9a9a8549d3e973de6d0303ee477aa68d201/dotfiles/base/.agents/skills/campaign-preflight/references/procedure.md), [hillclimb](https://github.com/joshuarli/usr/blob/bcdaf9a9a8549d3e973de6d0303ee477aa68d201/dotfiles/base/.agents/skills/hillclimb/SKILL.md), [hillclimb-preflight](https://github.com/joshuarli/usr/blob/bcdaf9a9a8549d3e973de6d0303ee477aa68d201/dotfiles/base/.agents/skills/hillclimb-preflight/SKILL.md).
- [XFX controller adapter](https://github.com/laputa-systems/xfx/blob/912f626baf425852cb6f65e98d51b460260e88f9/dev/campaign.xsh) and [verified archive resolver](https://github.com/laputa-systems/xfx/blob/912f626baf425852cb6f65e98d51b460260e88f9/dev/hillclimb.xsh): use actual shared distribution, generalize target launcher locally, not XFX domain assumptions.

## Later

- Cross-host same-architecture checkpoints and portable CPU contract, then compatible KVM/HVF arm64 migration; explicit oracle and two-host qualification.
- Full sparse/chunked content-addressed checkpoint history, live fork, portable single-file images, native XSH VM SDK and optional controlled networking, each separately scoped and qualified.
- Asterinas-native virtualization or XSH-oriented unikernel guest with minimal device surface; no implication of current host virtualization support.
