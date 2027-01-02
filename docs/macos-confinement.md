# macOS confinement contract (M-ARM SEC)

The M-ARM SEC family is the Apple Silicon threat-specific containment contract.
The [parity contract](parity.md) requires "HVF equivalent threat-specific containment
tests (not Linux mechanism parity)": the thirteen `M-ARM:SEC/*` case IDs grade what
actually confines an Apple Silicon monitor, not Linux jailer, seccomp or capability
mechanics that macOS does not have. This document is the design for those cases and
the contract their transcripts freeze.

## What confines a monitor on Apple Silicon

1. **The evaluator's Seatbelt profile** (`conformance/lib/session.xsh`,
   `sandbox_profile`). Every monitor the evaluator starts on macOS runs under
   `sandbox-exec -p` with this rule set:

   - `deny process-exec`, then `allow process-exec` for the bound runtime only.
   - `deny file-write*`, then write only under the case directory and to
     `/dev/null`.
   - `deny file-link` and `deny file-clone`: hard links and clones cannot alias
     another file's bytes into the case directory.
   - `deny file-read*` over the user home directories, the evaluator's own
     corpus/temporary roots and the system temporary directories, with
     `file-read-metadata` still allowed; reads are allowed under the runtime's
     directory, the candidate source tree, the case directory and the evaluator's
     unit scripts.
   - `deny network*` and only local Unix sockets in the case directory, unless the
     run carries a network grant (`Allowance.network`). There is no per-run
     network namespace on macOS; a grant is the host's own network.

2. **The signed runtime copy.** Releases stay unsigned; the evaluator verifies the
   unsigned pin, copies it to a private cache and ad-hoc signs the copy with
   `com.apple.security.hypervisor` only. Without that entitlement
   `hv_vm_create` is denied (`HV_DENIED`), which `M-ARM:ABI/entitlement-refusal`
   already grades.

3. **The monitor's own refusals.** Invalid arguments and configuration exit 153 or
   152; features outside the Apple Silicon board refuse with
   `VmmError.Unsupported` (exit 152): network interfaces, PCI (`--enable-pci`),
   snapshots (`--snapshot-dir`, `snapshot/create`, `snapshot/load`) and
   `PATCH /drives/{id}` to an unopenable path.

4. **Platform facts.** The monitor runs as the invoking user, is not setuid or
   setgid, starts no child processes (every vCPU is a thread), and the harness has
   no jailer on macOS; its only quota is the open-file limit the launcher prefix
   sets around the monitor (`SEC/quotas`).

## The thirteen cases

Each case prints fixed text derived only from booleans and refusal states, so the
transcript is deterministic; the wording is this board's contract and is frozen
from the Hypervisor.framework run like the other M-ARM families. "Enforced by"
names the mechanism the case actually exercises; an HVF case proves the macOS
contract even where the enforcing mechanism differs from Linux.

| Case | Observable | Enforced by |
| --- | --- | --- |
| `SEC/nonroot` | The monitor runs unprivileged: `root false` (the evaluator's effective user is not root and the monitor runs as the same user), `setuid false` (the signed copy has neither setuid nor setgid), then a probe boot prints its lines and exits 0. | The signed copy's mode; no privilege transition exists in the harness. |
| `SEC/path` | Paths outside the case directory are refused: a kernel or disk source naming `/etc/hosts` or a sibling directory outside the case directory (`../outside-path/...`) does not start the machine (`refused`), a path inside the case directory runs, and the outside files are unchanged. | Seatbelt read rules plus the monitor's configuration validation. |
| `SEC/symlink` | A symlink in the case directory pointing outside it is refused as a kernel or disk source (`far`, `loop`, `directory/disk: refused`); a symlink to a file inside is refused as well (the monitor opens sources without following links; there is no jail on macOS to resolve it), and the outside targets keep their bytes. | The monitor's source opens and Seatbelt's read grants. |
| `SEC/fd` | The monitor keeps only its own descriptors: a descriptor the harness leaves open at spawn (`exec 7</etc/hosts` in the launcher prefix) is closed at startup, so `lsof -p PID` names only `api.sock`, `console`, `disk`, `errors`, `input` and `v.sock` (`held ...`, `inherited false`); the held list names every path-carrying numeric descriptor, so an inherited outside file would show up by name. | `close_inherited()` in `src/main.xsh` (macOS has no `/proc/self/fd`, so it scans the descriptor range up to the open-file limit); the harness reads `lsof -p PID -Fn` in `session.descriptors`. |
| `SEC/socket` | The API and vsock sockets are created owner-only (`for its owner only`), and starting over an existing regular file or socket is refused without replacing it (`over a file: refused`, `afterwards a file`). | The server's `mkpath`/mode and the Unix socket bind rules. |
| `SEC/secret` | A secret the guest read from its disk and wrote back does not appear in the monitor's log (trace level), console or errors: `told false`. | The monitor logs paths, not guest data; macOS has no snapshot state/memory files yet to check in addition. |
| `SEC/network-grant` | With `Allowance.network` a tap request is refused as unsupported on this board (`exit 152`, the only network interface the macOS board refuses) and without a grant it refuses the same way; the guest still runs. | `Unsupported("network interfaces on Apple Silicon")`; the Seatbelt rule is exercised by `SEC/network`. |
| `SEC/quotas` | The launcher prefix sets the open-file limit (`ulimit -n 64`) and leaves the value it applied in the case directory; the case reports it (`limit 64`), counts the monitor's descriptors while 100 API clients are queued on the socket (`bounded true`: at most the recorded limit), then answers `GET /` after the clients close and the guest exits 0. | The launcher prefix (`RLIMIT_NOFILE` 64, the Linux jail's value) and `lsof -p PID` counting in `session.descriptors`. |
| `SEC/reap` | The monitor creates no child processes: while running `ps` shows no process whose parent is the monitor, and after the guest ends, TERM, INT and KILL no process whose arguments name the case remains (`0 children`, `left 0`). | The monitor runs vCPUs on threads; `process.list` over `ps`. |
| `SEC/malformed` | Malformed guest device input does not take the monitor down: the arm64 probe writes random values across the virtio-mmio window, offers malformed descriptor chains on the board's queues and touches the GIC distributor registers; the machine survives and the guest exits 0. | The virtio transport's bounds checks and the MMIO window decode in `src/platform/hvf/arm64.xsh`. |
| `SEC/entitlement` | The signed runtime carries exactly the hypervisor entitlement and nothing else: `codesign -d --entitlements :-` lists only `com.apple.security.hypervisor`; no `get-task-allow`, device or network entitlement is present, and the evaluator does not re-sign the subject with any. | The evaluator's signing step in `conformance/lib/evidence.xsh` (single-key plist). |
| `SEC/filesystem` | Writes stay inside the case directory: starting the monitor with `--log-path` or an API socket in a sibling directory outside the case directory is refused (nothing is created there), an API inside starts, and a log inside is written. | Seatbelt write rules. |
| `SEC/network` | Without a grant the runtime itself cannot open a non-Unix socket: a small XSH script run under the same profile has `net.request` and `net.listen` fail with `Operation not permitted` while a Unix socket in the case directory still works (`grant false: connect denied true, listen denied true, unix ok true`); with a grant neither is denied by the sandbox (`grant true: ... false, false, true`). | The Seatbelt `deny network*` rule and the `Allowance.network` switch. |

### Status

All thirteen cases are frozen in [expected.json](../conformance/expected.json)
and graded natively: `nonroot`, `path`, `symlink`, `fd`, `socket`, `secret`,
`network-grant`, `quotas`, `reap`, `malformed`, `entitlement`, `filesystem`,
`network`. No M-ARM SEC case stays blocked.

## What the contract deliberately does not cover

- Linux mechanisms with no macOS equivalent: seccomp filters, per-thread syscall
  filters, `no_new_privs`, capabilities, user namespaces, the bubblewrap jailer and
  `jail.xsh` resource limits. The Linux `L-X86:SEC/*` cases and
  `U:SEC/deny-default` grade those; the M-ARM SEC cases grade the macOS boundary.
- Kernel-level confinement of the hypervisor: Hypervisor.framework is the
  boundary; the monitor holds no host kernel surface beyond the framework and the
  runtime's own syscalls.
- Snapshot file secrecy: macOS snapshots are not implemented (below), so
  `SEC/secret` checks logs and console only.

## Implemented harness additions

- **Quotas** are applied by the launcher prefix
  `sh -c 'ulimit -n 64; ulimit -n > limit.txt; exec "$@"' sh` passed through
  `session.open(prefix:)`: `RLIMIT_NOFILE` 64, the Linux jail's value, around the
  monitor, with the applied value written to the case directory so the case can
  report it.
- **Descriptor listing** on Apple Silicon: `session.descriptors` reads
  `lsof -p PID -Fn` and keeps the path of each numeric descriptor; `SEC/fd`
  prints their base names, so the transcript does not depend on `lsof`
  formatting and a leaked outside file still shows up by name.
- **`SEC/path` outside reads** depend on the evaluator's evaluator-dir and
  temp-dir deny rules remaining in place; a change to `sandbox_profile` must keep
  those subpaths denied.

## Remaining M-ARM blocked IDs

- **Snapshot-dependent (34):** `SNAP/*` (28), `M-ARM:VSOCK/snapshot-disconnect`,
  and `M-ARM:API/create`, `load`, `override`, `refuse-uffd`,
  `refuse-external-state`. The Apple Silicon monitor has no snapshot support; the
  arm64 HVF codec that unlocks them is [hvf-snapshot.md](hvf-snapshot.md). The
  GIC state accessors are the runtime gap: `hv_gic_get/set_distributor_reg`,
  `hv_gic_get/set_redistributor_reg`, `hv_gic_get/set_icc_reg` (XSH-789, PR
  #1972, open at `fa673299`; its finding: `hv_gic_get_redistributor_reg`
  returns `HV_DENIED` until the vCPU's `MPIDR_EL1` affinity is set with
  `hv_set_sys_reg(.MpidrEl1, ...)`).

The two Darwin `PROVENANCE` cases grade Darwin observables instead of a port
of the Linux cases: `exec-chain` names the monitor's sandbox-bound signed
runtime copy, its program and its non-system text mappings (macOS has no
`/proc`), and `sysroot` reads the Mach-O runtime binary, its linked libraries,
codesign ad-hoc signature and entitlements. Both are in
[expected.json](../conformance/expected.json) and
[contract.json](../conformance/contract.json).
