# Apple Silicon (HVF) snapshot codec

Design for native and legacy snapshots of the Apple Silicon monitor
(`src/platform/hvf/arm64.xsh`). The Apple Silicon monitor has no snapshot
support yet: `--snapshot-dir` is refused at startup, `PUT /snapshot/create` and
`PUT /snapshot/load` answer 400, and the native `/xvmm/v1/snapshots/*` routes
answer 501. This document names the state an arm64 HVF codec must capture and
restore, the encodings and stores it reuses from the x86 codec, the `serve()`
plumbing it adds, and the 34 blocked `M-ARM` case IDs it unlocks.

The codec is gated on the runtime: the pinned `07c42cdad` release has no GIC v3
state accessors. XSH PR #1972 (open, head `fa673299`) adds
`darwin.hv_gic_get/set_distributor_reg`, `hv_gic_get/set_redistributor_reg` and
`hv_gic_get/set_icc_reg` for `XSH-789`. Its finding: `hv_gic_get_redistributor_reg`
returns `HV_DENIED` until the vCPU's `MPIDR_EL1` affinity is set with
`hv_set_sys_reg(.MpidrEl1, ...)`. The pin stays `07c42cdad` until a release
carries those ops; everything else below compiles against the pinned runtime.

## What a snapshot preserves

The paused board is
`Board(vm, memory, uart, cpus, slots, bus, pending, lines)`, where `cpus` is one
`Cpu(vcpu, index, on, running, offered)` per processor, `slots` is one
`Slot(id, model)` per virtio-mmio device (block disks and the socket device),
`bus` is one `transport.Transport` per slot, `pending` is the board's retry list
`Pending(device, queue)` and `lines` names the device SPI lines the board holds
up.

### Machine description

`machine.Machine` as the x86 state stores it: `vcpus`, `memory`, `boot`
(`kernel`, `initrd`, `arguments`), `drives` (`id`, `path`, `root`, `read_only`,
`partuuid`, `writeback`) and `vsock` (`guest_cid`, `path`). A load does not
reload boot images or the kernel; the RAM image carries the loaded kernel, the
device tree and the initrd. On Apple Silicon `track_dirty_pages` is always
false, `pci` is false and `interfaces` is empty (network interfaces are refused
at start; a state with interfaces is refused on load).

### Guest RAM

One contiguous range from `RAM_BASE` (`0x80000000`) of `machine.memory` bytes,
aligned to the framework's page size (16 KiB on Apple Silicon,
`hvf.page_size()`). The state binds the image to the SHA-256 of the full
backing, as on x86; restore copies the verified bytes into a fresh private
mapping before any device opens.

### Processors

Per `Cpu`, index `id` from 0:

- **Core registers** through `hvf.get_reg`/`set_reg`: `X0`–`X30`, `PC`, `CPSR`,
  `FPCR`, `FPSR` (all `darwin.HvReg` values).
- **SIMD and floating point**: `Q0`–`Q31`, 16 bytes each, through
  `darwin.hv_get_simd_reg`/`hv_set_simd_reg`. The pinned runtime has both; the
  host wrapper in `src/host/hvf.xsh` does not expose them yet.
- **System registers** through `hvf.get_sys`/`set_sys` (`darwin.HvSysReg`), in a
  pinned order and only the registers a guest can depend on:
  - read-write guest state: `MPIDR_EL1`, `SCTLR_EL1`, `ACTLR_EL1`,
    `CPACR_EL1`, `TTBR0_EL1`, `TTBR1_EL1`, `TCR_EL1`, `MAIR_EL1`, `AMAIR_EL1`,
    `VBAR_EL1`, `CONTEXTIDR_EL1`, `TPIDR_EL1`, `TPIDR_EL0`, `TPIDRRO_EL0`,
    `TPIDR2_EL0`, `SCXTNUM_EL0`, `SCXTNUM_EL1`, `CSSELR_EL1`, `AFSR0_EL1`,
    `AFSR1_EL1`, `ESR_EL1`, `FAR_EL1`, `PAR_EL1`, `ELR_EL1`, `SPSR_EL1`,
    `SP_EL0`, `SP_EL1`, `CNTKCTL_EL1`, `CNTV_CTL_EL0`, `CNTV_CVAL_EL0`,
    `MDSCR_EL1`, `MDCCINT_EL1`, the pointer-auth keys
    `APIA/APIB/APDA/APDB/APGAKEYLO/HI`, and the sixteen breakpoint and
    watchpoint quadruples (`DBGBVR/BCR/WVR/WCR0..15_EL1`);
  - identification registers (`MIDR_EL1`, `ID_AA64PFR0/1/2_EL1`,
    `ID_AA64ZFR0_EL1`, `ID_AA64SMFR0_EL1`, `ID_AA64DFR0/1_EL1`,
    `ID_AA64ISAR0/1/2_EL1`, `ID_AA64MMFR0..4_EL1`): captured only to compare
    against a fresh vCPU on the restoring host and refuse a mismatch
    (`incompatible-cpu`); never written back.
- **Virtual timer**: `CNTV_CTL_EL0` and `CNTV_CVAL_EL0` are in the system
  register set; the per-vCPU mask (`hv_get_vtimer_mask`/`hv_set_vtimer_mask`),
  the guest counter value `CNTVCT_EL0` at capture, and the offset
  (`hv_get_vtimer_offset`/`hv_set_vtimer_offset`). The framework contract is
  `CNTVCT_EL0 = mach_absolute_time() - offset`, and a fresh VM starts with the
  offset at the creation time. Restore therefore reads the fresh vCPU's offset
  (host now) and writes `offset - saved_counter`, so the guest counter resumes
  at the captured value; `CNTV_CVAL_EL0` stays the same absolute deadline in
  counter ticks. Host downtime is not added to the guest clock.
- **Power state**: `on` (PSCI `CPU_ON`/`CPU_OFF`). Capture requires the paused
  board, so `running` is always false; a state with it set is refused.
  `offered` is derived and not stored.

### GICv3 (requires XSH PR #1972)

The framework GIC is created before any vCPU and serves the vCPUs that exist
when the first one runs, so restore creates every vCPU before resuming any.

- **Distributor**, through `hv_gic_get/set_distributor_reg` (VM-level, offset
  0..0x10000, 4-byte aligned, 8-byte aligned in 0x6000..0x8000): `GICD_CTLR`
  `0x0`, and for the SPI range `32..127` (`SPI_BASE` 32, `SPI_COUNT` 96)
  the `IGROUPR` `0x80+4w`, `ISENABLER` `0x100+4w`, `ICENABLER` `0x180+4w`,
  `ISPENDR` `0x200+4w`, `ICPENDR` `0x280+4w`, `ISACTIVER` `0x300+4w`,
  `ICACTIVER` `0x380+4w`, `IPRIORITYR` `0x400+b`, `ICFGR` `0xc00+4w` and
  `IROUTER` `0x6000+8*intid` (64-bit slot, high half reads zero) words.
  `GICD_STATUSR` `0x10` and the read-only ID registers are not stored.
- **Redistributor**, per vCPU through `hv_gic_get/set_redistributor_reg`
  (offset 0..0x20000, 4-byte aligned), the eighteen offsets carrying SGIs and
  PPIs including the EL1 virtual timer PPI 27: `GICR_WAKER` `0x10008`,
  `IGROUPR0` `0x10080`, `ISENABLER0` `0x10100`, `ICENABLER0` `0x10180`,
  `ISPENDR0` `0x10200`, `ICPENDR0` `0x10280`, `ISACTIVER0` `0x10300`,
  `ICACTIVER0` `0x10380`, `IPRIORITYR0..7` `0x10400..0x1041c`, `ICFGR0`
  `0x10c00`, `ICFGR1` `0x10c04`.
- **ICC**, per vCPU through `hv_gic_get/set_icc_reg`: `ICC_SRE_EL1` `0xc665`,
  `ICC_CTLR_EL1` `0xc664`, `ICC_IGRPEN0_EL1` `0xc666`, `ICC_IGRPEN1_EL1`
  `0xc667`, `ICC_PMR_EL1` `0xc230`, `ICC_BPR0_EL1` `0xc643`, `ICC_BPR1_EL1`
  `0xc663`, `ICC_AP0R0_EL1` `0xc644`, `ICC_AP1R0_EL1` `0xc648`. Writes to
  `SRE` and `CTLR` are refused by the framework and ignored on restore.
- **SPI lines**: `lines` (device indices whose virtio SPI the board raised and
  has not seen acknowledged). After the GIC state is written, each recorded
  line is raised again with `hvf.set_spi(vm, layout.virtio_intid(device), true)`.
- **Ordering**: `hvf.create` → map RAM → `hv_gic_create` (distributor
  `0x3fff0000`, redistributor region `0x3dff0000` sized for the vCPUs) → add
  every vCPU → set each vCPU's `MPIDR_EL1` (`MPIDR_CORE | index`) → distributor
  state → each vCPU's redistributor and ICC state → core/system/vtimer state →
  re-raise `lines`. Setting `MPIDR_EL1` before any redistributor access is
  required by the #1972 finding; it is also the value PSCI affinity numbers
  depend on.

### ns16550a serial port

`uart.Uart`: `interrupt_enable`, `line_control`, `modem_control`, `scratch`,
`transmit_pending`, `divisor` and the buffered `input` (at most 64 bytes). The
`uart-v1` encoding is the x86 one: a 7-byte header followed by `input`
(`snapshot/control/control.xsh` `serial`/`restore_serial`).

### virtio-mmio devices and transports

- **Transport** (`mmio-v1`): per slot `device_type`, `features`, `queues`
  (`size`, `ready`, `descriptors`, `driver`, `device`, `next_available`,
  `next_used`, `event_index`, `settled`), `status`, `offered_page`,
  `accepted_page`, `accepted`, `selected`, `interrupt`, `generation`, and the
  board's `pending` retries. This is the x86 `transports.save` record
  (`{items, pending}` in JSON, same key names; `Pending` and
  `space.NotifiedQueue` are both `{device, queue}`), validated with the same
  checks: queue cursors balanced, accepted features a subset of offered, only
  legal status phases, validated descriptors and `available` index mismatch
  queued as pending.
- **Block device** (`block-v1`): the backing is synced and identified by image
  length, SHA-256, the 48-byte configuration and the 20-byte guest identity.
  The native image appends each drive's full extent after RAM in machine drive
  order; the legacy pair records the configured backing path and reopens it,
  refusing anonymous backings and process-local paths. A native load stages
  private unlinked `.tmp-<random>` copies with the original read-only policy
  (`snapshot/store/image.xsh` `disk`).
- **Socket device** (`vsock-v2`): `next_port`, `reset_event`, `event_ack`.
  Native publication refuses a device with live connections or pending packets
  (501 `unsupported`, as x86 `slots.stage` does), and legacy capture refuses
  them the same way. Restore opens a fresh listener
  (`.vsock-<random>` under the snapshot directory for native, the configured
  path for the legacy pair) and the device starts disconnected; when
  `event_ack` is set the published reset event is verified in queue 2 and its
  SPI raised, when `reset_event` is set and the device is active the reset
  event is published through `devices.notify`, as in `control.restore`.
- Not present on Apple Silicon: no `net-v1` record (no network device), no
  `keyboard-v1` record and no PCI transport (`pci-v1`); the board is
  virtio-mmio only.

## What is not cloned

- vsock host connections, open streams, queued packets, the listener and peer
  descriptors. A restored machine is disconnected and waits for fresh host
  connections.
- Host descriptors and handles: disk files, shared memory mappings, the API
  socket, the log and the console descriptor. A restore reopens or creates
  them; no descriptor, host pointer or mapping crosses the snapshot.
- Console bytes not yet read into `uart.input` and terminal state.
- Host time elapsed during downtime (the vtimer offset is re-based; the guest
  counter resumes at the captured value).
- API control state, log state and the pending API requests.

## State file encoding

The outer container stays `XVMMSTAT` as in `snapshot/state/format.xsh`: magic,
little-endian u32 version, four zero bytes, the lowercase hex SHA-256 of the
payload, then the payload, ending with the file; decode refuses inputs over
16 MiB, another magic, nonzero padding, a wrong digest or trailing data.

The x86 payload is KVM-shaped and is not reusable as is: `Processor` carries
fixed KVM structure sizes (144, 312, 4096, 392, 128, 1024, 64, 4 bytes, a CPUID
table and MSR rows), `require_layout` pins those lengths and three 520-byte
interrupt chips, and `take_processor` validates the CPUID table of every
processor. The arm64 codec therefore defines its own payload under the same
container with **version 2**:

- `machine` (export the existing machine field codec from `format.xsh`, so the
  byte layout is identical);
- `processors`: count, then per processor `id`, the 35 core register values in
  pinned `darwin.HvReg` order, the 512 SIMD bytes (`Q0`–`Q31`), the system
  register values in a pinned `darwin.HvSysReg` order (the list is part of the
  processor record version, `hvf-cpu-v1`), `vtimer` (mask, captured counter),
  `on` and `running`;
- `platform`: GIC distributor words, per-vCPU redistributor words and ICC
  values (fixed offset tables, `hvf-gic-v1`), and `lines`;
- `devices`: `uart-v1`, `mmio-v1`, `block-v1` per drive in machine order and
  `vsock-v2` when present, in that fixed order;
- `memory_digest`.

`format.decode` refuses version 2 with `Unsupported`, and the HVF decoder
refuses version 1, so a state written on one backend never restores on the
other. The HVF decoder validates everything before allocating RAM or opening a
device: version, digest, lengths and counts, processor count equal to
`machine.vcpus` and to the redistributor and ICC tables, memory in the board's
range and page-aligned, no interfaces, `pci` false, record kinds and order,
device states through `models.restore` and `transports.restore` checks, and
the saved identification registers against fresh vCPUs on the restoring host
(`Unsupported("incompatible CPU")` on mismatch).

## Files and stores

- **Native publication** reuses `snapshot/store/slots.xsh`, `image.xsh` and
  `memory.xsh` unchanged in structure: an `XVMMSNAP` v1 manifest (112 bytes:
  magic, version, flags, 16-byte generation, state length, memory length,
  memory SHA-256, state digest), the `XVMMSTAT` state, the full RAM image and
  the full drive extents in one file; private 0700 directory, exclusive
  `fs.lock`, `.tmp-` staging, `rename_noreplace` or replacement, directory
  sync, single-descriptor reader, generation and digest checks, and a load
  that leaves the machine paused.
- **Legacy pair** reuses `snapshot/store/pair.xsh`: `state` and `memory` files,
  an existing `memory` refused (no replacement), a placeholder `state` allowed.
  This is what `PUT /snapshot/create` and `PUT /snapshot/load` use, so it is
  the first milestone.

Darwin differences from the x86 path:

- There is no `/dev/shm`: `control.restore` and `control.load` pass
  `p"/dev/shm"` to `memory.restore`/`memory.private_copy`, and
  `lifecycle/board.xsh` has `RAM_DIRECTORY = p"/dev/shm"`. The arm64 codec
  passes its private work directory instead (the case directory the evaluator
  grants write access to, which is also the monitor's cwd, or a private temp
  directory inside it). `memory.mapping` maps a file and unlinks it; that
  unlinked shared mapping must be proven on macOS.
- There is no `/proc/self/fd`: `slots.directory()` resolves the retained
  directory descriptor through it. The Darwin slot adapter opens the directory
  with `unix.open_fd` (`directory`, `nofollow`), checks owner and mode 0700,
  and performs the slot operations through the pinned runtime's `fs`
  operations; if a required descriptor-relative primitive is unavailable,
  publish and restore return 501 `unsupported` before modifying a slot, as the
  publication contract requires.
- No KVM dirty log exists on HVF, so `track_dirty_pages` and differential
  capture are refused `Unsupported`: `SNAP/dirty`, `SNAP/host-writes` and
  `SNAP/diff` stay blocked on read-only mappings plus fault-based dirty
  marking.

## `serve()` plumbing

- `Monitor` gains `snapshots: slots.Grant` (default `Missing`). `serve()`
  keeps the `--enable-pci` refusal, stops refusing `--snapshot-dir`, and
  acquires the grant with `slots.acquire(options.snapshots)`.
- `serve_request` replaces the constant 501 answer to `routes.snapshot` with
  the x86 lifecycle flow: a non-native request keeps the 400 `invalid_request`
  answer; `routes.allowed` (publish only when `Paused`, restore only when
  `Configuring` and `!configured`, inspect in any phase); a missing grant is
  403 `denied`; wrong phase or generation 409 `conflict`; `Inspect` answers
  `slots.generation`; `Publish` calls `slots.publish` over the paused arm64
  board; `Restore` calls `slots.load`, installs the restored paused board and
  replaces `control.machine`, and a failed restore answers and ends the
  monitor with status 1. Refusals keep the x86 mapping: 404 `absent`, 422
  `malformed`/`incompatible`, 501 `unsupported`, 500 `io_error`/
  `publication_uncertain`.
- `perform` handles `routes.Create` by writing the legacy pair from the paused
  arm64 board and `routes.Load` by refusing a backend other than `File` and
  restoring from the pair; after a load `control.machine` is the restored
  machine and the phase is `Paused` unless `resume_vm` was set. A failed load
  ends the monitor with status 1; a failed create leaves the paused board
  resumable.
- `quiesce` already stops every vCPU (`hvf.stop`, `take_exit`, `step`); capture
  only runs on a paused board. Restored boards follow the same ownership as
  `build`: destroy vCPUs, VM, close devices, release RAM on any failure after
  staging and in `close_monitor`.

## Cases unlocked

The 34 blocked `M-ARM` IDs are the 28 `SNAP/*` cases, `VSOCK/snapshot-disconnect`
and the five API snapshot cases `create`, `load`, `override`, `refuse-uffd`,
`refuse-external-state`.

The legacy pair unlocks `M-ARM:API/create`, `load`, `override`, `refuse-uffd`,
`refuse-external-state` and `VSOCK/snapshot-disconnect` once arm64 case bodies
mirror the x86 ones (`conformance/cases/api.xsh` `created`, `loaded`,
`override`, `external_state`; `conformance/cases/vsock.xsh` `disconnect`), and
the SNAP cases that use the legacy API: `create`, `load`, `override`, `invalid`,
`pause`, `resume`, `repeated`, `quiescence`, `codec`, `truncated`, `version`,
`unknown`, `incompatible-cpu`, `incompatible-abi`, `full`, `file-memory`,
`writable-copies`, `flush`, `missing-memory`, `truncated-memory`. Native
publication adds `SNAP/crash`. Dirty tracking adds `dirty`, `host-writes` and
`diff`.

`conformance/cases/snap.xsh` drives the x86 probe (MSR/CPUID registers, LAPIC
and IOAPIC ports, the COM1 port, the x86 virtio window and `units/state.xsh`
edits the x86 `format.State`), so the `M-ARM` family needs its own case bodies
in an arm64 snap module, as the other arm64 families already have: the arm64
probe's `sysread`/`syswrite` for `CNTV_CTL`/`CNTV_CVAL`/`SCTLR`/`MPIDR`, the
GICv3 PPI 27 timer and virtio-mmio devices, and an arm64 `units/state.xsh`
that edits the version-2 state. `SNAP/cpu`, `interrupt`, `timer` and `devices`
in particular must be written against this board; their x86 transcripts are
not the arm64 contract.
