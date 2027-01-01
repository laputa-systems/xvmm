# Admitted parity contract

The [proposed unit plan](../conformance/plan.json) binds the minimum closing set. The [initial baseline](../conformance/baseline.json) pins that plan and the [Firecracker inventory](../conformance/upstream.tsv). Each inventory row names a test function in the pinned source, a disposition and either Linux case IDs or a reason. Replay proposes an unchanged test. Adapt proposes a fixture or profile change requiring review. Refuse checks explicit rejection of behavior outside the admitted profile. Exclude and defer never remove a required ID. Function names precede pytest parametrization. Replay is a nomination, never evidence of execution. Unresolved parameters and effects block freeze. Review exclusions and all adaptations independently before finalizing the epoch. XV0 controller freezes the exact case IDs, upstream test names, profiles, fixtures, expected effects and permitted normalization into the shared evaluator before implementation. The families below cannot be dropped to make the score green. Any addition or exclusion is a reviewed new epoch, not progress. A profile marked blocked remains required until the owner changes the scope.

The [native snapshot API](snapshot-publication.md) is available with `--snapshot-dir PATH` on Linux x86_64. Its single name, generation precondition and explicit resume differ from the Firecracker path API. Preserve the two-path tests and consumer evidence separately. The reviewed evaluator epoch that replaced the crash oracle keeps the same required ID and durability guarantees; `L-X86:SNAP/crash` now exercises native publication, interruption and modeled durable restart. The legacy two-path refusal and its positive control remain.

## Profiles

| Profile | Required native target | Oracle |
| --- | --- | --- |
| L-X86 | Linux x86_64 KVM, static fleet runtime/crabc; AMD primary, Intel coverage | Firecracker v1.19.0 exact binary; Laputa Linux and Asterinas PVH |
| L-ARM | Linux aarch64 KVM, static fleet runtime/crabc | Firecracker v1.19.0 arm64 exact binary |
| M-ARM | macOS Apple Silicon HVF, signed native executable/runtime | Same guest-visible specification and frozen Linux-reference transcripts; QEMU/HVF and BloodVM secondary witnesses where meaningful; firecracker-macos at `ba1c1af5` (Firecracker 1.19.0 on Hypervisor.framework) is the macOS behavioral reference and HVF implementation donor ([notes](firecracker-macos.md)). No Firecracker claim from the macOS port itself. |
| U | Host-independent XSH pure unit/model tests on all three | Virtio spec, API contract and independent model/property assertions |

**Documented HVF deviation.** `M-ARM:ABI/registers` writes 0 to `CNTV_CTL_EL0` with `CNTV_CVAL_EL0` at 0 and reads it back. Linux KVM stores the written value with ISTATUS cleared and computes ISTATUS only while ENABLE is set, so it reads 0; Hypervisor.framework computes ISTATUS on every read (CVAL 0 is in the past, so 4) and refuses `CNTHCTL_EL2`, so the monitor cannot trap the read. `expected.json` records the deterministic darwin-arm64 transcript with 4 under `hosts` and keeps 0 as the KVM contract value; nothing is normalized.

Platform-specific Linux confinement, PVH, TAP, snapshot CPU state and device support are explicitly tagged. Do not silently exclude failed tests on HVF; if the feature is not specified for HVF (e.g. seccomp) qualify its separate platform security contract. Freeze exact HVF networking scope in XV0: network disabled is default; if no network backend admitted there, refuse network requests explicitly and preserve vsock. Guest code/test transcript normalization may remove nondeterministic timing, generated PID, socket path and IDs only when declared and separately validated; never normalize guest data, error category, authorization, missing effects or cleanup. Compare success/error status, body schema and lifecycle state, plus observed host/guest effects. Do not demand bit-identical snapshot bytes or byte-identical prose errors unless a real consumer relies on them.

## Mandatory XV1 case families

Each family expands into individually frozen case IDs with positive and negative witnesses. Unless tagged otherwise, cover all applicable target profiles and U where possible.

| Family ID | Minimum cases / observable proof |
| --- | --- |
| ABI | Real VM/vCPU create, RAM map, register setup, run/exit/interrupt, cancellation and cleanup; wrong ABI/layout, unsupported KVM capability/CPU or HVF entitlement refused. |
| CFG | CLI --api-sock, --id, --no-api, --config-file, version; JSON machine/boot/drive configuration, read-only/read-write flags; invalid, duplicate, oversized, unknown or wrong-state requests; finite limits, pre-start updates and missing inputs. |
| API | Unix HTTP GET/PUT/PATCH for admitted boot-source, machine-config, drives/{id}, actions InstanceStart, vm pause/resume, snapshot/create and snapshot/load, required post-load drive override; fragmented requests, invalid method/route/body, disconnect, repeated actions, state/error effects. Explicit unsupported response for other endpoints. |
| BOOT-X86 | Linux direct kernel and PVH ELF/Asterinas, initramfs and boot arguments; 1/2/4 vCPU as supported, interrupt controllers/timer and serial boot, guest reboot/shutdown, bad images, overlap/truncation/refusal. |
| BOOT-ARM | Linux arm64 DTB, kernel/initramfs, GIC/timer/serial, SMP, shutdown; L-ARM and M-ARM native witnesses. |
| RAM | Checked address arithmetic, bounds, holes, alignment, permissions, device access, mapping lifetime, zero fill and guest memory isolation; guard at edges, guest mutation and failed setup. |
| VQ | Split-ring descriptor walking, cycle/index/length/order checks, feature negotiation, avail/used wrap, ordering/notification/event index if advertised, reset, malformed request and concurrency; every advertised feature has cases. No unbounded traversal or allocation. |
| PCI | L-X86 only. Laputa passes `--enable-pci` with `--log-path` and `--level Warning`. Prove root presence and absence with the flag on and off, config and BAR relocation or refusal, immutable configured queues, notifications, MSI-X, real store disk reads, writes and flushes. Restore the BAR and queue state, override the store and verify fresh guest writes after resume. |
| BLK | Real read/write/flush, correct bytes and error, readonly, capacity/boundary, scatter/gather and multiple disks; device reset, cancel, failed disk and no cross-VM disk mutation. |
| IRQ | Interrupt delivery/acknowledgment, timer monotonicity, serial input/output, shutdown and cancellation; no lost wakeups/deadlock across pause/reset. |
| NET | L-X86/L-ARM explicit TAP only, off by default; packet transmission/reception, link and queue reset, malformed packets, bounded I/O and no undeclared egress; HVF scope/refusal as frozen. No guest access to host control socket. |
| VSOCK | Host and guest connection, bidirectional data and EOF, reset/invalid CID, backpressure, cancellation, connection policy and snapshot disconnect semantics. |
| SNAP | Pause/resume, CPU/interrupt/timer and all admitted devices; exact dirty pages incl host device writes, Full/Diff, file memory restore, disk flush and independent writable copies, overrides, repeated restores, invalid state/missing/truncated memory, incompatible CPU/ABI/version and crash publication. No cross-VMM state interchange. |
| SEC | Nonroot execution, no_new_privs and Linux per-thread filter verification, permitted syscall set and denied operations, jail/path/symlink/FD boundaries, host socket/secret isolation, explicit network grant, quotas, process/thread reaping, denied malformed guest inputs. HVF equivalent threat-specific containment tests (not Linux mechanism parity). |
| CONSUMER | Actual pinned Laputa Linux and Asterinas x86 guest boot, barrier, trust journal, restore, two-guest isolation, persistent cache identity and cleanup. Existing harness asserts serial/output state; adapters only select binary and explicitly documented platform path, not altered assertions. |
| PROVENANCE | Runtime and sysroot verified; process/exec evidence proves no Firecracker/QEMU/BloodVM/libkrun subject delegation; independent evaluator identifies candidate revision; mutation controls fail wrong/missing/hung/fixture-recognizing subject. |

### API configuration before snapshot load

Firecracker records its pre-boot path before applying a configuration request that reaches its controller, so it refuses a later snapshot load even after the request failed there. XVMM records a configuration when a configuring write is accepted, even when the resulting machine description is unchanged; a rejected request has no effect and leaves a later load eligible. No frozen case distinguishes the two, and an accepted configuration write still refuses a load.

### Legacy snapshot pair replacement

The legacy two-file `PUT /snapshot/create` refuses to replace an existing pair, and refuses unsafe targets before mutating either name (`docs/lanes.md`). Firecracker permits replacement of existing snapshot files, so this is a deliberate departure recorded here; `L-X86:SNAP/crash` now covers the native single-publication path instead. `L-X86:PCI/bar-snapshot` now gives each of its two capture rounds its own snapshot names, keeping its transcript and its BAR checks while the refusal holds. The refusal itself is a required positive control in `tests/host/snapshot.xsh`.

### Security and durability invariants

For `L-X86:VQ/malformed`, Firecracker completed a read with an eight-byte request header. Its [original result](../conformance/reference-failure.json) remains a reference failure. XVMM requires all 16 header bytes before backend I/O. Consume the malformed chain with used length zero and leave status and data untouched. All later requests retain their original expectations, including the successful sector 7 read. The owner approved this exception after independent review.

Before the guest probe, `L-X86:VQ/malformed` runs the candidate block module in a separate sandbox. After a valid read it installs a filter that terminates the process on pread64, pwrite64, pwritev2, fsync or fdatasync during truncated reads, writes and flushes. Review this list whenever the backend changes. `U:BLK/boundary` checks the data and disk sentinels and follows the refusals with a successful read.

Guest-controlled bytes are untrusted (even in trusted-guest testing). Test malformed JSON, boot images, virtio descriptors, device requests and snapshot manifests via bounded property/fuzz cases, seed regression corpus, and mutation controls. Verify all failure paths close fds, unmap memory, release locks and reap processes without host-wide side effects. Do not run a production exploit suite on the user's shared hosts; use authorized disposable test hosts. Independently review the complete native TCB and all guest-to-host boundaries; tests are evidence, not proof of absence of escapes. Snapshot manifests carry format/version, host compatibility, image and disk identity, memory size and digest/integrity; validate bounds and compatibility before mapping; publish atomically after durable writes; old good state remains intact under injected faults. Treat memory/checkpoint contents as sensitive; no production secrets in fixtures or reusable templates, no arbitrary external import. Unknown mandatory state refuses. Reference security defect or crash stays labeled reference_failure; do not deliberately reproduce unsafe behavior. Resolve the contract with independent review before counting a case.

## Explicitly out of initial scope

PCI beyond the x86 consumer transport, UEFI, vhost-user, asynchronous block engine, GDB, nested virtualization, custom CPU templates beyond admitted caller contract, MMDS, balloon/pmem/hotplug, entropy device unless required by guest qualification (entropy for branch correctness separately required), rate limiter API unless real callers need it, huge-page optimization, pre-copy, UFFD lazy restore, host migration, external Firecracker state import, generic hardware emulation, Windows and arbitrary passthrough. Each excluded feature must be recognized/refused where its API could be requested, rather than silently accepted. XV0 inventories actual fleet callers; if any exclusion is needed by an admitted caller, expand scope before freeze or document explicit owner-approved non-support. Logging and basic lifecycle diagnostics are required; full Firecracker metrics schema is not unless used by admitted callers.

## Mechanical score and oracle

Use shared hillclimb runner from architecture pin, XFX adapter pattern, repo-owned protected case ledger and unit map. Buildlib tasks run the reference and candidate with isolated scratch dirs, same guest input hashes, known host capability profile, fixed deadlines, deterministic case IDs. Store raw per-case output/error/effect receipts and explicit verdicts: native_pass, unsupported, incorrect, blocked, delegated, untested, excluded, reference_failure. No pass when required proof is missing. Leading metrics: causal gap counts per unit and prerequisite readiness; lagging: exact native required ID set per profile. Controller recomputes both at each integration, fails any accepted ID loss, missing ID, changed evaluator/corpus or native identity. Worker cannot edit trusted inputs. Negative controls must include reference-as-subject, fake serial nonce, missing case, hang, unauthorized side effect, unsupported required behavior, identity mismatch, modified corpus, and actual regression. No broad normalization or count-only ratchet.

The planned commands and dependency graph are in roadmap. Full gate includes all retained cases, no unsupported/incorrect/blocked/delegated/untested required IDs, no reference failure unresolved in required surface, independent review and required hardware evidence. Preflight also proves real improvement, regression rejection, pre-existing debt and shared-interface effects before autonomous dispatch.

## XV2 additional families (freeze after XV1)

Generation DAG/lineage, checkpoint integrity and recovery, branch parent/child/sibling isolation, disk/RAM/CPU/device consistency, same-host rewind and restore, fresh entropy/network/identity policy, bounded resources and cancellation, XSH guest agent exec/stdio/exit and no host delegation, immutable image manifest and no secret inheritance. Compare actual guest state and independent mutations, not only manifest metadata. Explicit unsupported portable cross-host imports until a separate profile exists. All XV1 cases retained.

## XV4

Asterinas guest already required in XV1. Extend with ten recovery rounds and native XSH corpus against pinned Linux/Asterinas guest controls. Asterinas host requires real hardware virtualization probe and its own frozen host ABI + security profile. No native claim from guest qualification or Linux delegation.
