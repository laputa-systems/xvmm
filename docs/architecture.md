# XVMM architecture

Binding design choices are in [roadmap](roadmap.md); this is their interface and reference map. The x86 KVM boundary runs guests from XSH; the arm64 and HVF boundaries have test witnesses only. No performance claim or security certification follows from this design.

## System boundary

One supervisor outside each VMM process (existing buildlib/Laputa lifecycle), one unprivileged VMM per VM. Management uses a private Unix socket, a typed XSH API/CLI and a compatible Firecracker adapter. It is not reachable from guest devices. No daemon or host-wide manager in the VMM. The host must independently enforce filesystem, network, credential and resource policy.

```text
Laputa / usr / xd / xfx / buildlib
        typed XSH client + Firecracker API subset
        lifecycle owner / configuration validation
        board + boot loader + snapshot coordinator
          | pure/checked virtio models and guest address space
          | capability-limited Disk, Packet, Stream, Irq, Clock, Ram
        typed host service boundary (no arbitrary guest pointers)
          | Linux KVM x86_64 / aarch64 | macOS arm64 HVF
          | crabc Linux sysroot       | Apple ABI + signed entitlement
        hardware virtualization + kernel
```

### Contracts

PCI configuration ports and memory-mapped configuration space share device configuration bytes. A read returns both the bytes and the resulting transport state. Apply that state before the next element of a repeated port read, including indirect PCI_CFG accesses to registers with read side effects. MSI-X addresses carry all 64 bits through the signed XSH integer and the little-endian KVM request. KVM errors propagate to the caller.

| Proposed module | Responsibility / constraint |
| --- | --- |
| src/contracts | Coordinator-owned typed addresses, lengths, handles, lifecycle, errors, capability profiles, portable device state. Freeze before lanes. |
| src/host + native/abi | Small explicit OS ABI: open/close, ioctl, mmap, run, interrupt, cancellation, atomic memory operations, clocks, event and I/O handles. Audit ABI widths/alignment/constants against pinned headers; no hardcoded guessed layouts. No guest policy or device emulation. |
| src/memory | Own guest memory mappings; overflow-safe range validation, no raw host address crossing into device model, page ownership, alignment, permissions, checked access; atomic acquire/release operations across shared guest rings. |
| src/boot | x86 PVH and direct Linux protocol, arm64 DTB/direct boot. Validate image ranges and entry points. CPU feature contracts and interrupt setup by backend. |
| src/virtio and src/devices | Split rings, feature negotiation, device reset, notifications, block, serial/interrupt/timer, net and vsock. Bounded queue size, traversal, allocation and requests. Refuse invalid descriptors rather than trusting guest memory. Typed services for all host effects. |
| src/api + src/lifecycle | Strict request bounds, lifecycle states, ownership and cleanup, boot/config validation; distinguish malformed, unsupported, wrong-state, I/O and policy refusal. No API capability silently accepted but ignored. |
| src/security | Privilege separation, syscall policy, descriptor inventory, restricted host paths and egress, credentials never inherited, resource caps, lifecycle and failure cleanup. Effects are not OS confinement. |
| src/snapshot | Quiesce vCPUs and device I/O, flush disks and capture CPU, devices, clocks, interrupts and RAM. Publish [one native slot generation](snapshot-publication.md) with the full disk images. Check version and host compatibility. Diff needs a separately versioned encoding. Refuse Firecracker state blobs. |
| src/checkpoint + src/branch | Later generation DAG, clone isolation and crash durability, distinct identity/entropy/network policy. |
| src/agent | Later XSH guest-side protocol, never a host command execution proxy. |

Concurrency: begin with one state-owning coordinator and bounded vCPU workers, synchronous device work with explicit ownership, simple lock ordering and interrupt/wakeup protocol. Freeze register/state transitions and snapshot quiescence contract before splitting workers. Host handles are non-copyable at the logical level and close exactly once; error paths, partial startup and cancellation reap all threads/children/maps. Model pure device transitions where possible; test with in-memory fakes and real guests. Raw guest shared memory can change concurrently; every access must be bounded and correct despite mutation. Do not infer safety from static effects or an audited tiny ABI shim: the runtime, generated code, FFI, kernel and device logic all belong to the trusted computing base.

For XSH ABI gaps, use the pinned runtime's xsht api and native probes. Generic operations belong in XSH/crabc (separate authority to change upstream), not a growing XVMM private FFI layer. Crabc is a mandatory Linux build/qualification lane, not a future optional optimization; the current x86 support limitation must remain explicit. The shipped XSH runtime must actually be rebuilt/linked for the required sysroot if necessary; linking a helper against crabc does not prove that the monitor runtime uses crabc. On macOS use native platform linking and HVF entitlement, no glibc/musl/crabc pretense.

### Trusted ABI probes

On x86 Linux, run `tests/host/state.xsh` with the campaign XSH and an absolute XSH_MODULE_PATH pointing to `src`. It copies state between two stopped, empty VMs on one host. It checks a random register value and rejects incomplete register images. The checked Linux ioctl interface zero-fills missing input bytes for queries. XVMM requires complete register structures, 40-byte CPUID entries and 8-byte MSR values on writes. The probe assumes the fixed 4096-byte extended state supported by the current snapshot encoding. It does not establish migration compatibility or guest resume.

The Linux release workflow at the pinned XSH commit explicitly sets `XSH_LIBC=crabc`. Its `dev/crabc.lock` names the same sysroot as [the probe](../sources.lock.json). The Linux target suffix alone cannot establish libc identity. The probe compiles against crabc headers with Linux UAPI headers separately checked, then links a static executable through the sealed driver. The pinned runtime `9dd90cb10` is that static PIE release (RELRO, immediate binding, static TLS, no interpreter or shared libraries) and carries Crabc libc markers; [crabc.json](../conformance/crabc.json) records the locked Crabc release, archive digest and libc.a member receipts. `ABI/crabc-runtime` runs the KVM probe on it and `PROVENANCE/sysroot` checks those facts on the binary. The release `release-9dd90cb10f2abd04420fc06fe99a5418b279f99a` also publishes `crabc-sysroot-receipts.json` (672425 bytes, SHA-256 `b25c99db8d31f83e2853993c3eb0ab79b10fb95c66fe97c74b394d52fc9cdb59`): per Linux target the Crabc release, archive digest, sorted libc.a members with sizes, the source revision and the `xsh`/`xsht` binary digests. The XSH release still requires independent product provenance at qualification.

XSH releases stay unsigned by owner decision (no release-pipeline signing change). The Apple Silicon grading host pins the unsigned aarch64-apple-darwin release asset digest in [runtime.json](../conformance/runtime.json) (`hosts.darwin-arm64`). Hypervisor.framework refuses `hv_vm_create` without the `com.apple.security.hypervisor` entitlement, so at use the evaluator verifies that the unsigned binary equals the pin, copies it into a private cache directory (`~/.cache/xvmm/signed-<pin>-<entitlement digest>`) and ad-hoc signs the copy with `codesign -s - --force --entitlements` and the entitlement text `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.hypervisor</key><true/></dict></plist>` (the same text as [tests/host/hvf.plist](../tests/host/hvf.plist)). The signed copy's digest is not deterministic, so it is never the pin: a grade records it as derived evidence (`derived.xsh-signed` in the report). The deterministic inputs for reproducing the copy are the unsigned release digest, the entitlement text and the signer flags.

The two programs in [native/abi](../native/abi) are temporary single-page test fixtures. Run only the repository's trusted input with a supervisor deadline. XSH supplies a fresh challenge. Linux returns raw port and byte pairs through halt. The reference boots the ELF containing that code and resets at the guest's reset request. HVF uses the instruction pair in [nonce-arm64.S](../tests/host/nonce-arm64.S) and returns the exception class and register value. These different exit mechanisms are checked separately. Neither probe implements a product backend.

`src` does not use the probes. The runtime owns its VM, memory slot and vCPU handles, and offers checked access by offset, copies of exit data, typed register operations, a run that another thread can interrupt, and destruction in reverse ownership order. It retains the memory mapping while any slot is registered. Arbitrary caller pointers and unrestricted ioctls stay outside the API. XSH owns the loader, event dispatch, serial, reset and device policy. Remove the Linux probe when the pinned runtime has these operations, and the HVF probe when the runtime has the same for HVF.

## Reference selection and exact pins

Freeze these choices in the first epoch. Source pins identify inspected revisions; asset metadata below is from published locks or release metadata, not downloaded/verified bytes. XV0 resolves all remaining target artifacts, kernel headers, fixtures and release checksums and records receipts in a machine-readable lock. No unpinned main, latest, remote shell installers or floating OCI tags in the evaluator.

| Reference | Pin | Role |
| --- | --- | --- |
| [Firecracker](https://github.com/firecracker-microvm/firecracker/tree/2877ca690fcb45557ec9322bd5cca36a5883d941) | v1.19.0, 2877ca690fcb45557ec9322bd5cca36a5883d941 | Linux behavioral and integration oracle, not runtime dependency. x86 binary SHA-256 per Laputa lock: 2f356bb4eeb6b2a2d7985825f68d88025a15d61b3018143c641c692de9da7c7a. Pin arm64 binary separately before grading. |
| [BloodVM](https://github.com/Deepam02/bloodvm/tree/da15244a9f85af3a433de4ce1bbb3e2601c53dc9) | da15244a9f85af3a433de4ce1bbb3e2601c53dc9 | MIT design donor: host/vmm separation, direct KVM/HVF, queue checking, pre-copy and sparse restore after parity. Not a security oracle. |
| [firecracker-macos](https://github.com/exoharness/firecracker-macos/tree/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd) | ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd (v1.19.0-2) | Apache-2.0 macOS behavioral reference and HVF implementation donor: Firecracker 1.19.0 with its Linux substrate swapped for Hypervisor.framework, pipes/kqueue and an in-process IPv4 network. Read-only reference, not a runtime dependency or import. No jailer/seccomp, snapshots do not cross Linux and macOS, no host PCI or UFFD. Harvest notes in [firecracker-macos.md](firecracker-macos.md). |
| [smolvm](https://github.com/smol-machines/smolvm/tree/4eace484f0dd635b7ea54e18f17e27946ed64064) | 4eace484f0dd635b7ea54e18f17e27946ed64064 | Apache-2.0 product/lifecycle and checkpoint semantics donor; libkrun-based, not the chosen low-level architecture. |
| [Laputa](https://github.com/laputa-systems/laputa/tree/7c314c136da9133e71d418af152e3169fdcbf340) | 7c314c136da9133e71d418af152e3169fdcbf340 | Actual first customer, test harness and guest fixtures. |
| [Asterinas fork](https://github.com/laputa-systems/asterinas/tree/680d844df49b5636b5742afa85783a2ec152c4dc) | 680d844df49b5636b5742afa85783a2ec152c4dc | Laputa's locked guest kernel, ELF digest documented as 2094ddbf806ecab05c7956424fb5ba5805b5ce0c50fd16f9059925f799d5aceb. Verify actual published payload identity. |
| [Buildlib](https://github.com/laputa-systems/buildlib/tree/d2cf4d149c76bf0046e13189de9f01abce1b78b3) | d2cf4d149c76bf0046e13189de9f01abce1b78b3 | Verified download/extraction, task graph, VM supervision, ELF/Mach-O and release gates. buildlib-xsh.zip 336351 bytes, SHA-256 a33943d14397ad8fa8264a9181f3480fa891e170479dedc528b75acef5a86fe9. |
| [XSH](https://github.com/laputa-systems/xsh/tree/9dd90cb10f2abd04420fc06fe99a5418b279f99a) | release-9dd90cb10f2abd04420fc06fe99a5418b279f99a | Pinned campaign runtime ([runtime.json](../conformance/runtime.json)): Crabc-linked x86_64 Linux musl `xsh`/`xsht` for the Linux host, unsigned aarch64-apple-darwin `xsh` for the Apple Silicon host, ad-hoc signed at use with the hypervisor entitlement; `xsh --build-info` names its Crabc sysroot. The bootstrap tooling pins its own runtime in `bootstrap/buildlib-tasks.lock` and `bootstrap/xsht.lock`. |
| [crabc](https://github.com/joshuarli/crabc/tree/9e3b3d6cb8670098d07a99885dc77a82e5821e3d) | release-9e3b3d6cb8670098d07a99885dc77a82e5821e3d | Linux owned sysroot linked into the pinned XSH runtime; not proof of qualified support. README survey at 31ea7b81350ac40bdbd284832f2d7377720699bf. |
| [usr](https://github.com/joshuarli/usr/tree/bcdaf9a9a8549d3e973de6d0303ee477aa68d201) | bcdaf9a9a8549d3e973de6d0303ee477aa68d201 | Campaign protocol, orchestration, admission, experiment policy. |
| [XFX](https://github.com/laputa-systems/xfx/tree/912f626baf425852cb6f65e98d51b460260e88f9) | 912f626baf425852cb6f65e98d51b460260e88f9 | Concrete consumer of shared hillclimb controller. |
| [Shared hillclimb](https://github.com/joshuarli/usr/releases/tag/hillclimb-release-faa7bfd9fe6e23779552e608a4607b66e3117f02) | faa7bfd9fe6e23779552e608a4607b66e3117f02 | Archive 13528 bytes, SHA-256 d32342437c48a31659423af5dc31cdca470c33de1ab9a3860dffe8ac6589be75, per XFX resolver. Verify archive AND extracted file hashes. |

Bootstrap asset metadata (SHA-256, bytes):
- XSH darwin arm64 raw: dd41deaf3cc7c417c21dbb52e6fa7e65fc60d71e249cab65d91d3234a45bee38, 24560688.
- XSH Linux arm64 raw: 83c6d1f7231aafd396cba00176d8bbbf9771d06d98984f9adc76b712c5b627af, 25337800.
- XSH Linux x86_64 raw: e5aba37fe0a5d0673f47422f4be63c1d586c615d1b9896cdec93ffca3526fc69, 32149608.
- crabc-static-aarch64-unknown-linux-musl.tar.xz: c3aee4fa92a7c41d6ff844d2c5fcdf6f07d176627a54e227dfbc3bad225ac6a9, 1997368.
- crabc-static-x86_64-unknown-linux-musl.tar.xz: f71ca9c5ab44dbc151fcfc5541214d9066946088128bac1be0945d1b9c1a6297, 2006896.

Use release archives containing xsht as needed, verify their checksums separately. Correct a pin only by reviewed epoch, never silently. Preserve upstream MIT/Apache notices and attribution for any adapted code; keep donor-derived and original code provenance, no GPL implementation import. Project license to be established under fleet policy before publishing code; references do not set XVMM's license.

## Verified source map

- [BloodVM queue](https://github.com/Deepam02/bloodvm/blob/da15244a9f85af3a433de4ce1bbb3e2601c53dc9/vmm/virtio/queue.blood), [KVM](https://github.com/Deepam02/bloodvm/blob/da15244a9f85af3a433de4ce1bbb3e2601c53dc9/host/kvm.blood), [architecture](https://github.com/Deepam02/bloodvm/blob/da15244a9f85af3a433de4ce1bbb3e2601c53dc9/docs/architecture.md), [prepare](https://github.com/Deepam02/bloodvm/blob/da15244a9f85af3a433de4ce1bbb3e2601c53dc9/bloodvm/prepare.blood): port ideas, not unchecked guest-memory assumptions. Do not adopt its MMIO optimization or pre-copy first.
- [Laputa system/firecracker.xsh](https://github.com/laputa-systems/laputa/blob/7c314c136da9133e71d418af152e3169fdcbf340/system/firecracker.xsh): reuse caller unchanged with explicit binary substitution fixture, not a shim that implements missing product features.
- [Laputa barrier](https://github.com/laputa-systems/laputa/blob/7c314c136da9133e71d418af152e3169fdcbf340/system/firecracker_barrier.xsh): reuse immutable input-key and lease semantics, separate XVMM format keys. [Asterinas input lock](https://github.com/laputa-systems/laputa/blob/7c314c136da9133e71d418af152e3169fdcbf340/infra/asterinas/inputs.lock), [qualification](https://github.com/laputa-systems/laputa/blob/7c314c136da9133e71d418af152e3169fdcbf340/docs/ASTERINAS.md): pin and reuse guest proof, do not duplicate guest build.
- [SmolVM checkpoint specification](https://github.com/smol-machines/smolvm/blob/4eace484f0dd635b7ea54e18f17e27946ed64064/crates/smolvm-checkpoint/FORMAT.md): lineage, CPU contract, bounded decoder and atomic asset identities; own smaller format, not an obligatory import/export target.
- [firecracker-macos kvm-ioctls](https://github.com/exoharness/firecracker-macos/tree/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd/crates/kvm-ioctls): [hv.rs](https://github.com/exoharness/firecracker-macos/blob/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd/crates/kvm-ioctls/src/hv.rs), [vcpu.rs](https://github.com/exoharness/firecracker-macos/blob/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd/crates/kvm-ioctls/src/vcpu.rs), [device.rs](https://github.com/exoharness/firecracker-macos/blob/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd/crates/kvm-ioctls/src/device.rs): PSCI, exit decode, GIC, vtimer and dirty-page semantics to translate into the XSH-native HVF backend; read, not copied. Also its [network](https://github.com/exoharness/firecracker-macos/tree/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd/crates/network) stack (rootless networking donor) and [integration tests](https://github.com/exoharness/firecracker-macos/blob/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd/test/test_firecracker.py) (snapshot chains, forks, SMP, balloon, hotplug). Notes: [firecracker-macos.md](firecracker-macos.md).
- [Buildlib README](https://github.com/laputa-systems/buildlib/blob/d2cf4d149c76bf0046e13189de9f01abce1b78b3/README.md): locks, safe_extract, tool cache, release assets, ELF/Mach-O, task runner and vm supervisor; reuse instead of duplicating. Buildlib VM supervision currently QEMU-specific; add a repo-local adapter over existing primitives, propose generalization upstream only as separately authorized.
- [Crabc README](https://github.com/joshuarli/crabc/blob/31ea7b81350ac40bdbd284832f2d7377720699bf/README.md): x86 support in development, hardening profile not yet shipped. Do not claim compatibility from an artifact's mere presence.
