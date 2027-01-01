# firecracker-macos harvest notes

Reference: [exoharness/firecracker-macos](https://github.com/exoharness/firecracker-macos/tree/ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd) at
commit `ba1c1af54d3eb563d42b1b8f1fb438ad8497f7fd` (release `v1.19.0-2`, 2026-12-31),
Apache-2.0. It builds Firecracker v1.19.0 (`upstream.env`: source SHA-256
`bf11b08ba51604489816619aa48ab93d2373f4d1997e6d999cc24a3bc2391549`) with its Linux
substrate crates replaced by macOS ones. Role: **macOS behavioral reference and HVF
implementation donor**, read only. It is not a runtime dependency, no Rust crate or
compatibility shim is imported, and nothing in the evaluator or the security contract changes.

## What it is

Firecracker's VMM, API, devices and snapshot code are its own; the patch (`patches/firecracker.patch`,
966 lines) swaps `kvm-ioctls` for a Hypervisor.framework one (`crates/kvm-ioctls`), adds
`vmm-sys-util` eventfd/epoll/timerfd on pipes and kqueue, replaces TAP/nftables with an in-process
network (`crates/network`, smoltcp), and stubs `linux-libc`, `memfd`, `userfaultfd`. Each VM is
one `firecracker` process; the binary is ad-hoc signed with `com.apple.security.hypervisor`
(`entitlements.plist`), without which `hv_vm_create` returns `HV_DENIED`.

Limitations recorded by its README: no jailer or seccomp; snapshots do not cross between Linux
and macOS; guest networking is IPv4-only (TCP/UDP, only the gateway answers pings); disk `fsync`
on macOS does not empty the drive cache (last writes can be lost on power loss); not supported:
vhost-user, io_uring, host PCI, huge pages, userfaultfd. Its CI does not run hardware-backed VM
tests; the source was inspected, not executed, for these notes.

## Hypervisor.framework bindings (`crates/kvm-ioctls/src/hv.rs`)

- Return codes mapped to KVM errno: `0xfae94002` EBUSY, `4003` EINVAL, `4005` ENOMEM, `4006`
  ENODEV, **`4007` EACCES (missing hypervisor entitlement)**, `4008` EFAULT, `400f` ENOTSUP.
  Configuration objects from `hv_vm_config_create` / `hv_gic_config_create` are freed with
  `os_release`.
- `hv_vm_config_get_max_ipa_size` → `hv_vm_config_set_ipa_size(config, bits)` → `hv_vm_create(config)`;
  `hv_vm_destroy()` destroys the process's VM (one VM per process, EBUSY on a second).
  `hv_vm_get_max_vcpu_count` returns 64 on the tested host.
- `hv_vm_map(host, ipa, size, flags)` with `HV_MEMORY_READ=1`, `HV_MEMORY_WRITE=2`, `HV_MEMORY_EXEC=4`;
  `hv_vm_unmap(ipa, size)`; `hv_vm_protect(ipa, size, flags)`.
- `hv_vcpu_create(&vcpu, &exit, null)` returns the exit pointer that stays valid for the vCPU;
  it must run on the thread that created the vCPU. `hv_vcpu_run`, `hv_vcpus_exit(ids, count)`,
  `hv_vcpu_destroy`.
- Registers: `hv_vcpu_get/set_reg(u32)` (`HV_REG_X0=0` … `HV_REG_PC=31`, `FPCR=32`, `FPSR=33`,
  `CPSR=34`), `hv_vcpu_get/set_sys_reg(u16)`, `hv_vcpu_get/set_simd_fp_reg(u32, u128)` (the setter
  takes the vector in `v0`, so Rust needs inline asm), `hv_vcpu_set_vtimer_mask(vcpu, bool)`,
  `hv_vcpu_set_vtimer_offset(vcpu, u64)`.
- GIC: `hv_gic_config_create`, `hv_gic_config_set_distributor_base`, `hv_gic_config_set_redistributor_base`,
  `hv_gic_create(config)`, `hv_gic_set_spi(intid, level)`, `hv_gic_get/set_distributor_reg(u16)`,
  `hv_gic_get/set_redistributor_reg(vcpu, u32)`, `hv_gic_get/set_icc_reg(vcpu, u16)`.
- Exit reasons: `CANCELED=0`, `EXCEPTION=1` (syndrome, virtual_address, physical_address),
  `VTIMER_ACTIVATED=2`.
- `mach_absolute_time()` is the guest counter source (24 MHz on Apple Silicon).

## vCPU and exit semantics (`crates/kvm-ioctls/src/vcpu.rs`)

- The framework vCPU is created lazily on the thread that first runs it; registers set before
  that are queued per vCPU ("waiting") and applied at creation, the timer last. KVM's capability
  values are emulated on top (max vCPUs from `hv_vm_get_max_vcpu_count`, 32764 memslots).
- **All vCPUs must be created before any runs**: the interrupt controller serves the vCPUs that
  existed when the first one ran. The last vCPU to be created restores the GIC distributor state
  of a snapshot and wakes the others; then each writes its per-vCPU GIC registers.
- Initial state of a vCPU: `MPIDR_EL1 = 1<<31 | (id & 0xf) | ((id>>4)&0xff)<<8 | ((id>>12)&0xff)<<16`
  (16 per cluster, as KVM); `SCTLR_EL1 = 0x30d00800` (MMU and caches off); a vCPU started by
  PSCI CPU_ON gets `PC = entry`, `X0 = argument`, `CPSR = 0x3c5` (EL1h, DAIF masked), `SCTLR_EL1`
  reset again. ID registers are masked like KVM: SME bits of `ID_AA64PFR1_EL1`, PMU bits of
  `ID_AA64DFR0_EL1` cleared. Writes to system registers whose current value already equals the
  value are skipped (identification registers cannot be written).
- Register state saved in a snapshot (KVM core+system ids translated to the framework):
  X0–X30, SP (`SP_EL0`), PC, PSTATE, SP_EL1, ELR_EL1, SPSR_EL1 (four more SPSRs read zero),
  Q0–Q31, FPSR, FPCR; and the system registers MPIDR_EL1, MIDR_EL1, ID_AA64PFR0/1, DFR0/1,
  ISAR0/1, MMFR0/1/2, MDCCINT_EL1, MDSCR_EL1, SCTLR_EL1, ACTLR_EL1, CPACR_EL1, TTBR0/1_EL1,
  TCR_EL1, APIA/B/D/GAKEYLO/HI, AFSR0/1, ESR_EL1, FAR_EL1, PAR_EL1, MAIR_EL1, AMAIR_EL1,
  VBAR_EL1, CONTEXTIDR_EL1, TPIDR_EL1, SCXTNUM_EL1, CNTKCTL_EL1, CSSELR_EL1, TPIDR_EL0,
  TPIDRRO_EL0, SCXTNUM_EL0, and 16 hardware breakpoint registers of each kind.
- **Timer**: the guest's `CNTVCT` is `mach_absolute_time() - offset` (wrapping); the offset starts
  as `mach_absolute_time()` at VM creation so the guest counter starts at zero. Writing the
  counter register sets `offset = mach_absolute_time() - value` and pushes it to every vCPU with
  `hv_vcpu_set_vtimer_offset` before its next run. KVM's register ids for the timer are swapped
  (KVM's `CNTV_CVAL` id reads the counter, KVM's `TVAL` id is CVAL). On `VTIMER_ACTIVATED` the
  vCPU unmasks the virtual timer (`hv_vcpu_set_vtimer_mask(vcpu, false)`) and continues: the
  framework's GIC delivers the interrupt.
- Exit loop: CANCELED → continue (an immediate-exit request is honoured in the wait before the
  next run, where the wait returns EINTR). Exception decode by `ESR_EL2` EC = `syndrome >> 26 & 0x3f`:
  - `0x01` WFI/WFE → skip the instruction (the framework already waited for an interrupt).
  - `0x16` HVC, `0x17` SMC (skip) → PSCI/SMCCC (below).
  - `0x18` system-register trap → a read (`syndrome & 1`) of an unknown register writes zero to
    `X[Rt]` unless Rt is 31; the instruction is always skipped (write ignored).
  - `0x20` instruction abort, `0x24` data abort → `physical_address` is the faulting IPA;
    fault type `syndrome >> 2 & 0xf == 1` is a translation fault (also how the framework reports
    the first write to a read-only page); `write = syndrome & 1<<6`, cache maintenance
    `syndrome & 1<<8` (skipped), `ISV = syndrome & 1<<24`, size `1 << (syndrome >> 22 & 3)`,
    register `(syndrome >> 16 & 0x1f)`, sign-extend `bit 21`, 64-bit register `bit 15`. Memory
    slots are consulted first: a fault in a slot with a dirty log unprotects the page, marks it
    dirty and retries; outside any slot (or without a dirty log) a data abort is an MMIO exit;
    an instruction abort is ENOSYS (no execute from device memory). ISV clear (e.g. pair load/
    store) is ENOSYS, as KVM reports NISV. A write to a registered ioeventfd address with a
    matching datamatch is consumed (not an exit); its value comes from `X[Rt]`.
  - An MMIO read exit carries a buffer the VMM fills; **the read is written back into `X[Rt]`
    (with sign extension when SSE is set, masked to 32 bits when SF is clear) at the start of the
    next run**, before any `hv_vcpu_run`, so register state is complete at the next exit and in a
    snapshot taken while paused after an MMIO read.
- **PSCI over HVC** (`x0` function id; results in `x0`, two's complement on error):
  - `0x84000000` PSCI_VERSION → `0x10001` (PSCI 1.1); `0x80000000` SMCCC_VERSION → `0x10001`.
  - `0x84000002` CPU_OFF → the vCPU powers off until a CPU_ON.
  - `0x84000003`/`0xc4000003` CPU_ON: target `x1 & 0xffffff` (affinity = low 24 bits of MPIDR),
    entry `x2`, argument `x3` → 0; already on → `-4`; no such vCPU → `-2`.
  - `0x84000004`/`0xc4000004` AFFINITY_INFO: target `x1` → 0 when on, 1 when off, `-2` unknown.
  - `0x84000006` MIGRATE_INFO_TYPE → 2; `0x8400000a` PSCI_FEATURES: 0 for the supported ids
    (version, cpu_off, cpu_on both encodings, affinity_info both, migrate_info_type, system_off,
    system_reset, features, smccc_version), else `-1`.
  - `0x84000008` SYSTEM_OFF → shutdown event (Firecracker exits 0); `0x84000009` SYSTEM_RESET →
    reset event. Any other id → `-1`.
  Note this is the same PSCI 1.1 answer Linux KVM gives Firecracker: KVM defaults to
  `KVM_ARM_PSCI_LATEST` (1.1) and Firecracker only sets the `KVM_ARM_VCPU_PSCI_0_2` feature bit,
  never `KVM_REG_ARM_PSCI_VERSION`. The `arm,psci-0.2` in the macOS FDT therefore describes the
  conduit, not the version word returned.

## GIC through KVM device attributes (`crates/kvm-ioctls/src/device.rs`)

- Creation on the GIC init attribute from the distributor and redistributor base addresses
  Firecracker wrote earlier (its board: distributor `0x3fff0000` 64 KiB, redistributors below it,
  one 128 KiB frame per vCPU). There is no ITS in the framework: Firecracker's ITS device is a
  dummy.
- Distributor registers are addressed by offset: `GICD_STATUSR` (`0x10`) reads zero; the
  `IROUTER` range `0x6000..0x8000` is 64-bit in the framework but Firecracker reads/writes its
  two 32-bit halves — the low half sets the route (affinity 0), the high half is ignored on
  write and reads zero. Snapshot distributor writes are buffered and applied once all vCPUs exist.
- Per-vCPU state that must be read on the vCPU's own thread (snapshot reading a vCPU's register
  list does it): 18 redistributor offsets — `GICR_WAKER` `0x10008`, `IGROUPR0` `0x10080`,
  `ISENABLER0` `0x10100`, `ICENABLER0` `0x10180`, `ISPENDR0` `0x10200`, `ICPENDR0` `0x10280`,
  `ISACTIVER0` `0x10300`, `ICACTIVER0` `0x10380`, `IPRIORITYR0..7` `0x10400..0x1041c`, `ICFGR0`
  `0x10c00`, `ICFGR1` `0x10c04`; and nine ICC registers — `ICC_SRE_EL1` `0xc665`, `ICC_CTLR_EL1`
  `0xc664`, `ICC_IGRPEN0_EL1` `0xc666`, `ICC_IGRPEN1_EL1` `0xc667`, `ICC_PMR_EL1` `0xc230`,
  `ICC_BPR0_EL1` `0xc643`, `ICC_BPR1_EL1` `0xc663`, `ICC_AP0R0_EL1` `0xc644`, `ICC_AP1R0_EL1`
  `0xc648`; writes to SRE and CTLR are expected to fail and ignored. They are written back at the
  vCPU's creation (after the distributor restore when it is last).
- Line injection: GSI `n` is interrupt id `32 + n`; an irqfd write pulses
  `hv_gic_set_spi(intid, true)` then `hv_gic_set_spi(intid, false)` (edge). GSI routing accepts
  only `IRQCHIP` entries; MSI routing is ENOTSUP (no PCI on this block). `KVM_DEV_ARM_VGIC_GRP_NR_IRQS`
  is ignored: the framework's count is fixed and larger.

## Memory and dirty pages (`crates/kvm-ioctls/src/memory.rs`)

- Host page is 16 KiB: guest address, size and host address of a slot must all be multiples of
  16384. Slots are keyed by guest address; same id at another base is EINVAL; overlap is EEXIST;
  zero size removes the slot and unmaps it.
- Mapping flags are `READ|WRITE|EXEC`, or `READ|EXEC` when the slot is read-only or dirty-logged.
- Dirty logging: one bit per 16 KiB host page. Taking the log (`get_dirty_log`) atomically clears
  the words and write-protects each contiguous run of set pages again (`hv_vm_protect(..., RO)`).
  The first guest write to a protected page faults with a translation fault; the handler gives
  the page `READ|WRITE`, sets its bit and retries the instruction. A `missing` fault outside a
  dirty page should not be treated as MMIO if a page was transiently unmapped.
- Discard (`discard_guest_memory`): unmap the host range from every slot that covers it, call
  the replacement (e.g. MADV_FREE / hole punch / re-map), map it again, re-mark those pages dirty
  and give them write access. This is how balloon free-page reporting returns memory to macOS.

## VM object (`crates/kvm-ioctls/src/vm.rs`)

- One VM per process; `timer_offset` initialized to `mach_absolute_time()` (guest counter 0).
- ioeventfd: registered per MMIO address with an optional `(value, width)` datamatch; duplicate
  datamatch is EEXIST; a matching write notifies the eventfd and does not exit.
- irqfd: an eventfd hook, active only after the GIC exists; drops writes that arrive earlier.
- Capability answers Firecracker checks: IOEVENTFD, IRQFD, USER_MEMORY, ARM_PSCI_0_2,
  DEVICE_CTRL, MP_STATE, ONE_REG, READONLY_MEM = 1; NR_MEMSLOTS = 32764; MAX_VCPUS from the
  framework.
- `vmm-sys-util` on macOS: eventfd is a counter plus a pipe (pollable), with hooks for
  irqfd/ioeventfd; epoll and timerfd are kqueue; signal handlers use `EVFILT_SIGNAL`.

## Network (`crates/network`)

No TAP on macOS without root, so Firecracker's process is the other end of the cable: guest
virtio-net frames (12-byte `virtnet` header) go to an in-process smoltcp TCP/UDP stack that
terminates guest TCP connections and UDP flows and continues them with host sockets. A JSON file
named after `host_dev_name` gives `gateway`, `guest`, `host`, `interface` and nftables `rules`; a
control Unix socket next to it accepts `nft` command batches (atomic: all or none) and
`connect <port>` (host into guest). `rules.rs` parses the nft subset Exo writes (inet tables,
input/forward/prerouting/postrouting chains, `ct state established,related`, `iifname`/`oifname`,
`ip saddr/daddr` with sets and timeouts, `ct status dnat`, `dnat ip to`, `masquerade`, verdicts
accept/drop/reject). IPv4 only; only the gateway answers pings; 1024 flows, 120 s UDP timeout.

For xvmm this is a donor for rootless networking on Apple Silicon, not parity work: the M-ARM
`NET` family is only `disabled` and `refuse`, so no in-process stack is needed for the 178
cases, and the Linux backend keeps TAP. If a later scope admits HVF networking, this is the
architecture to design from (without importing smoltcp or the Rust code).

## Integration tests (`test/test_firecracker.py`, `fc.py`, `test_network.py`)

`fc.py` drives the real macOS `firecracker` binary through the Firecracker API socket with an
Exo initramfs + ext4 rootfs and a vsock agent; `run.sh` runs each test in its own process, four
at a time. The designs worth reusing for M-ARM cases (adapted to the probe guest and the API
harness):

- commands run without privileges (`uid=10001`); CPU loops on 4 vCPUs overlap; all vCPUs start
  on every boot over 60 boot/stop cycles; pause stops guest progress (a ticking writer is
  resumed and counted); snapshot chain (1 vCPU ×3, 4 vCPUs ×5): pause → `PUT /snapshot/create`
  → stop → new process → `PUT /snapshot/load` → resume, with `/dev/shm` and disk checksums and a
  ticks file that must keep advancing, `nproc` must still equal the vCPU count; snapshot forks
  (one snapshot, four copies, drive `PATCH` overrides, each resumes and writes its own name to
  memory and disk); free memory returns to macOS after balloon free-page reporting; balloon
  inflate (`PATCH /balloon`) and statistics; memory hotplug (grow 512→+1024 MiB, snapshot with
  `track_dirty_pages: false`, load and resume, then shrink); network rule tests (direct,
  proxy/dnat, connect).

## Smoke on sentry (2027-01-01)

Downloaded `firecracker-macos-v1.19.0-2-aarch64.tgz` (1,800,514 bytes, SHA-256
`3c3a2338d6d5bece3666db8a06f22a3c85c85d8ac7140c04312cf858b948a09a`, matching the published
`.sha256`), the README's guest files (`vmlinux-6.18.56` 19,597,824 bytes, `ubuntu-24.04.squashfs`
95,956,992 bytes from the Firecracker CI bucket `20261105-6ea6634994fa-0/aarch64`) and ran it on
sentry (macOS 27.3.1, Apple Silicon) without building: the extracted `firecracker` binary
(4,223,888 bytes, SHA-256 `e3864f94…`) is ad-hoc signed with the hypervisor entitlement and
`hv_vm_create` succeeds. `--no-api --config-file vm.json` (2 vCPUs, 512 MiB, read-only squashfs,
`init=/bin/bash`) reached the bash prompt in 0.123, 0.091 and 0.104 s over three cold starts
(median 0.104 s). Through the API socket: InstanceStart to prompt 0.151 s; `PATCH /vm` Paused 204;
`PUT /snapshot/create` Full with `track_dirty_pages: true` 0.57 s (state 8,384 bytes, memory file
536,870,912 bytes); `PUT /snapshot/load` in a new process 0.007 s (204). That makes it a workable
interim way to run Linux microVMs locally on Apple Silicon in place of smolvm for shell-level
work; it is not the evaluator and has no bearing on parity scores.

## What translates into the XSH-native design

- **Board**: `src/boot/arm64/layout.xsh` and `board.xsh` already use this layout (RAM
  `0x80000000`, kernel `0x80200000`, FDT top 2 MiB, PL031 RTC `0x40001000`, ns16550a
  `0x40002000`, GICv3 distributor `0x3fff0000` with per-vCPU 128 KiB redistributors below, SPI
  base 32 count 96, PSCI over hvc, 24 MHz clock, timer PPIs 13/14/11/10). The redistributor
  address for N vCPUs is `0x3fff0000 - N * 0x20000`.
- **PSCI expectations** for `src/platform/hvf` and the M-ARM ABI cases: version 1.1 (`0x10001`)
  on both Linux KVM and the macOS reference; CPU_ON/AFFINITY_INFO/CPU_OFF semantics, error
  values and SMCCC version as listed above; the `exit` transcript reads `0=10001`.
- **vCPU state** for snapshot capture/restore: the core + system register lists above; fresh
  vCPU `CPSR 0x3c5`, `SCTLR_EL1 0x30d00800`, MPIDR formula; CNTVCT = `mach_absolute_time - offset`
  (offset 0 at start); vtimer mask/unmask on `VTIMER_ACTIVATED`.
- **Exit decode** for `src/platform/hvf`: EC 0x16/0x17 PSCI, 0x18 sysreg trap as zero read, 0x01
  WFI skip, 0x20/0x24 aborts with the ISS bit layout above; MMIO read completion before the next
  run; ISV=0 refused; instruction aborts not MMIO.
- **GIC** for `src/platform/hvf` and SNAP: create after all vCPUs exist? — no: create before
  runs and require every vCPU created before any run; restore distributor once, per-vCPU
  redistributor + ICC register lists at creation; read per-vCPU GIC registers on the vCPU's own
  thread when saving state; edge `set_spi(32 + gsi)` pulses for irqfd-style injection.
- **Memory**: 16 KiB alignment (IPA, size, host pointer); always map EXEC; dirty pages by
  read-only mapping plus fault handling, one bit per 16 KiB page, re-protect on taking the log;
  discard via unmap/replace/remap for balloon-style return.
- **Not imported**: the kvm-ioctls KVM ABI emulation (KVM register ids, `kvm_regs` layouts), the
  `linux-libc`, `memfd`, `userfaultfd` shims, the eventfd/epoll/timerfd emulation, and the
  smoltcp stack. XSH's `darwin.hv` surface stays the interface; `hv_vcpu_set_vtimer_mask` and
  `hv_vcpu_set_vtimer_offset`, `hv_gic_get/set_icc_reg` and `hv_gic_get/set_redistributor_reg`
  are the framework calls this reference uses that `docs/hvf-backend.md` should cover for
  snapshot parity (the current XSH-759 surface lists `set_spi`/`set_irq`, vtimer mask/offset,
  and `registers()`-style lists; the GIC register getters/setters are the gap to raise with the
  lane).
