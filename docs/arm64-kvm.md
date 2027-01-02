# Linux arm64 KVM backend

XVM-1 requires 187 L-ARM cases graded on a Linux arm64 KVM host. XVMM boots
arm64 guests only under Apple Hypervisor.framework (`src/platform/hvf/arm64.xsh`)
and its KVM backend (`src/host/kvm.xsh`, `src/lifecycle/board.xsh`) is x86-64
only: `KVM_SET_TSS_ADDR`, `KVM_CREATE_IRQCHIP`, `KVM_CREATE_PIT2`, the x86
`kvm_regs`/`kvm_sregs`/`kvm_fpu` layouts, port I/O exits and PVH/bzImage
loading. This note designs the arm64 KVM board, names the XSH operations it
needs, and records how to run functional tests in a nested Linux arm64 VM on
Apple Silicon. Nested results never mark an L-ARM case native, never close
XVM-1 and support no performance claim.

## Board

The guest-visible machine is the one `src/boot/arm64/layout.xsh` and
`src/boot/arm64/board.xsh` already describe (it mirrors Firecracker's arm64
microVM and the M-ARM board):

| Part | Guest view | KVM handling |
| --- | --- | --- |
| RAM | `0x80000000`, one range, at most 1 GiB; first 2 MiB system memory, kernel Image at `0x80200000`, FDT in the last 2 MiB | one `KVM_SET_USER_MEMORY_REGION` slot (`linux.kvm_set_memory`) |
| GICv3 | distributor `0x3fff0000` (64 KiB), redistributor region `0x3dff0000` (32 MiB, 128 KiB per processor), SPI base 32, 96 SPIs | `KVM_CREATE_DEVICE` type 7, `KVM_SET_DEVICE_ATTR` `GRP_ADDR` `DIST`/`REDIST`, then `GRP_CTRL` `CTRL_INIT`; emulated in the kernel, no exits |
| Timer | architected EL1 virtual timer, 24 MHz timebase, PPI 27, `CNTV_*_EL0` | in-kernel; no exits, the monitor injects no PPI |
| PSCI | 0.2 over HVC (`KVM_ARM_VCPU_PSCI_0_2`) | in-kernel CPU_ON/OFF/AFFINITY_INFO; SYSTEM_OFF and SYSTEM_RESET raise `KVM_EXIT_SYSTEM_EVENT` |
| Serial | ns16550a `0x40002000`, 8-byte frame, SPI 33 | `KVM_EXIT_MMIO`; `src/devices/serial/uart.xsh` unchanged |
| RTC | PL031 `0x40001000`, SPI 32, reads zero | `KVM_EXIT_MMIO` |
| virtio-mmio | 8 frames at `0xc0001000 + 4096*i`, SPIs 34+ | `KVM_EXIT_MMIO`; `src/virtio/mmio/transport.xsh` unchanged |

The device tree is `board.encode(cpus, memory, command, initrd_start,
initrd_size, devices)` unchanged, written at `layout.fdt_address(size)`; the
kernel is loaded with `boot.arm64.image.load`.

## Files

| File | Change |
| --- | --- |
| `src/host/kvm_arm64.xsh` | new: arm64 KVM ABI — capability numbers, GICv3 device and attribute numbers, ONE_REG register ids, the `kvm_vcpu_init`/`kvm_create_device` input bytes, the interface check and the run page exit decode |
| `src/platform/arm64/kvm.xsh` | new (design, to write once the XSH operations exist): the monitor and board — VM and VGIC setup, vCPU init, run loop, MMIO and system-event handling, API routes copied from the M-ARM board minus snapshots |
| `src/main.xsh` | (to change) select the board by host: Darwin runs `platform.hvf.arm64`, Linux `aarch64` runs `platform.arm64.kvm`, other Linux keeps `lifecycle/events.xsh` |
| `tests/host/arm64-kvm.xsh` | new: pure checks of the ids, encoders and exit decode (present); a live smoke test on a Linux arm64 host with `/dev/kvm` (M5) |
| `docs/arm64-kvm.md` | this note |

Reused unchanged: `boot.arm64.{dtb,board,layout,image}`, `memory.guest`,
`devices.serial.uart`, every `devices.*` model, `virtio.mmio.transport`,
`virtio.queue.ring`, `lifecycle.devices`, `lifecycle.log`, `api.*`.

KVM-specific, with no HVF counterpart: VM creation without the x86 interrupt
chip calls, the VGICv3 device, ONE_REG register access, in-kernel PSCI and
timer, interrupt lines through `KVM_IRQ_LINE` instead of `hvf.set_spi`, and
the run page exit decode.

## XSH surface

The pinned campaign runtime `07c42cdad` already covers the generic calls;
their request numbers and structures are identical on arm64.

Existing and sufficient unchanged:

- `KVM_GET_API_VERSION`, `KVM_CHECK_EXTENSION`, `KVM_GET_VCPU_MMAP_SIZE`,
  `KVM_CREATE_VM` (type 0), `KVM_CREATE_VCPU` through `linux.ioctl`;
- `linux.kvm_set_memory` (`KVM_SET_USER_MEMORY_REGION` 0x4020ae46),
  `linux.kvm_dirty_log` (`KVM_GET_DIRTY_LOG` 0x4010ae42);
- `linux.kvm_map_vcpu`, `linux.kvm_exit_fd`, `linux.kvm_run`,
  `linux.kvm_take_exit`, `linux.kvm_stop` (`KVM_RUN` 0xae80, `immediate_exit`
  at run page byte 1, `exit_reason` at offset 8 — the arm64 `struct kvm_run`
  differs only in the union payloads);
- `KVM_IRQ_LINE` 0x4008ae61, 8-byte `kvm_irq_level` (level injection; on arm64
  the irq is AArch64-encoded: `KVM_ARM_IRQ_TYPE_SPI << KVM_ARM_IRQ_TYPE_SHIFT |
  spi` = `0x01000000 | spi`, type shift 24);
- `KVM_GET_MP_STATE`/`KVM_SET_MP_STATE` 0x8004ae98/0x4004ae99, 4 bytes;
  `KVM_GET_VCPU_EVENTS`/`KVM_SET_VCPU_EVENTS` 0x8040ae9f/0x4040aea0, 64 bytes;
  `KVM_GET_CLOCK`/`KVM_SET_CLOCK`, `KVM_SIGNAL_MSI`, `KVM_IRQFD`.

The entries for `KVM_GET_REGS`, `KVM_SET_REGS`, `KVM_GET_SREGS`, `KVM_SET_SREGS`,
`KVM_GET_FPU`, `KVM_SET_FPU`, `KVM_GET_LAPIC` and the MSR/CPUID ones carry
x86 structure sizes in their request numbers (arm64 `KVM_GET_REGS` is
0x8360ae81 for the 864-byte `kvm_regs`, x86 is 0x8090ae81 for 144 bytes). The
arm64 backend uses ONE_REG only and never issues them.

Missing, to be added in XSH (another owner; no pin bump in this lane; filed as
XSH-798 and XSH-799 in laputa-systems/xsh PR #1986):

Plain buffer requests — add the constant to `net_constants` and a shape to
the guarded ioctl catalogue:

| Request | Number | Structure |
| --- | --- | --- |
| `KVM_ARM_VCPU_INIT` | 0x4020aeae | 32-byte `kvm_vcpu_init`: u32 target, u32 features[7]; `Shape::Fixed(32)` |
| `KVM_ARM_PREFERRED_TARGET` | 0x8020aeaf | same 32 bytes written by the kernel; `Shape::Fixed(32)` |
| `KVM_CREATE_DEVICE` | 0xc00caee0 | 12-byte `kvm_create_device`: u32 type, u32 fd (out), u32 flags; `Shape::Fixed(12)` or a dedicated op returning the descriptor |
| `KVM_GET_REG_LIST` | 0xc008aeb0 | `kvm_reg_list`: u64 n, u64 reg[n]; `Shape::Counted { header: 8, entry: 8 }` — snapshots only |
| `KVM_ARM_VCPU_FINALIZE` | 0x4004aec2 | c_int 4 — SVE only, optional |

Pointer-carrying requests need dedicated runtime operations; the guarded ioctl
refuses structures whose pointer field the kernel follows:

| Request | Number | Structure | Needed operation |
| --- | --- | --- | --- |
| `KVM_SET_DEVICE_ATTR` | 0x4018aee1 | 24-byte `kvm_device_attr`: u32 flags, u32 group, u64 attr, u64 addr (host pointer to the value) | `linux.kvm_set_device_attr(device, group, attr, value: Bytes?)`: runtime allocates the value buffer, stores its address in `addr`, passes 0 when no value (VGIC `CTRL_INIT`) |
| `KVM_GET_DEVICE_ATTR` | 0x4018aee2 | same, `addr` points at an output buffer | `linux.kvm_get_device_attr(device, group, attr, length) -> Bytes` |
| `KVM_HAS_DEVICE_ATTR` | 0x4018aee3 | same, `addr` ignored | `linux.kvm_has_device_attr(device, group, attr) -> Bool` |
| `KVM_GET_ONE_REG` | 0x4010aeab | 16-byte `kvm_one_reg`: u64 id, u64 addr (host pointer to the register value) | `linux.kvm_get_one_reg(vcpu, id) -> Bytes`; value size is `1 << ((id >> 52) & 0xf)` (1 to 8 bytes for core and system registers) |
| `KVM_SET_ONE_REG` | 0x4010aeac | same | `linux.kvm_set_one_reg(vcpu, id, value: Bytes)` |

The runtime's running-vCPU guard already covers type byte 0xae, so it must
also apply to these operations as it does to `linux.ioctl`.

## Run loop and exits

Build, in the order `src/lifecycle/board.xsh` builds the x86 machine and
`src/platform/hvf/arm64.xsh` builds the M-ARM one:

1. Refuse network interfaces (no NIC model on this board, as on M-ARM), check
   the vCPU count against `layout.MAX_VCPUS`, the memory size against
   `layout.SYSTEM_MEM`/`layout.FDT_SIZE`/`layout.RAM_LIMIT`; open devices;
   allocate RAM (`layout.memory`); load the Image, initrd and device tree.
2. Open `/dev/kvm`; `KVM_GET_API_VERSION` = 12; `KVM_CHECK_EXTENSION` for
   `KVM_CAP_USER_MEMORY` (3), `KVM_CAP_DEVICE_CTRL` (89), `KVM_CAP_ONE_REG`
   (70), `KVM_CAP_ARM_PSCI_0_2` (102), `KVM_CAP_IMMEDIATE_EXIT` (136) and
   `KVM_CAP_ARM_VM_IPA_SIZE` (165, at least 32 bits); `KVM_GET_VCPU_MMAP_SIZE`
   a positive multiple of the page size. `kvm_arm64.require_interface` checks
   these.
3. `KVM_CREATE_VM` type 0; `KVM_CREATE_DEVICE` `KVM_DEV_TYPE_ARM_VGIC_V3` (7);
   `KVM_SET_DEVICE_ATTR` `GRP_ADDR`/`DIST` = `layout.GIC_DIST`,
   `GRP_ADDR`/`REDIST` = `layout.redist_address()`, then
   `GRP_CTRL`/`CTRL_INIT` (no value). The 32 MiB redistributor region holds
   256 frames of 128 KiB, above `layout.MAX_VCPUS`.
4. `KVM_SET_USER_MEMORY_REGION` slot 0 for the whole RAM at
   `layout.RAM_BASE`, `log_dirty` from `machine.track_dirty_pages`.
5. For each vCPU: `KVM_CREATE_VCPU(i)`; `KVM_ARM_PREFERRED_TARGET` for the
   target; `KVM_ARM_VCPU_INIT` with features `[PSCI_0_2]`;
   `linux.kvm_map_vcpu` and `linux.kvm_exit_fd`; ONE_REG writes `MPIDR_EL1` =
   `0x80000000 | i`, `PSTATE` = 965 (EL1h with DAIF masked) and, for CPU 0,
   `PC` = entry and `X0` = FDT address with `X1..X3` zero. `SCTLR_EL1` keeps
   KVM's reset value (0x30d00800, MMU and caches off).

The monitor stays single-threaded and polls: API interests, every vCPU
`exited` descriptor, the console while the UART has room, and device
interests. Before polling it resumes every vCPU with `linux.kvm_run`. On a
vCPU exit it takes the run page with `linux.kvm_take_exit` and decodes it with
`kvm_arm64.decode`:

- `KVM_EXIT_MMIO` (6): `phys_addr` at 32, `data[8]` at 40, `len` at 48,
  `is_write` at 52. Addresses route to the ns16550a (writes to stdout, level
  changes through `KVM_IRQ_LINE` with `irq = 0x01000000 | (SPI_BASE + SERIAL_GSI)`
  = `0x01000000 | 33`), the
  PL031 (reads zero) and the virtio-mmio frames (`transport.read`/`write`,
  line `irq = 0x01000000 | (VIRTIO_GSI + SPI_BASE + device)` = `0x01000000 | (34 + n)`).
  A read reply is
  written to run page offset 40 before the vCPU runs again.
- `KVM_EXIT_SYSTEM_EVENT` (24): type 1 (SHUTDOWN) and type 2 (RESET) end the
  machine with status 0, matching the M-ARM board's PSCI SYSTEM_OFF and
  SYSTEM_RESET; any other type is a failure.
- `KVM_EXIT_SHUTDOWN` (8): status 0. `KVM_EXIT_FAIL_ENTRY` (9),
  `KVM_EXIT_INTERNAL_ERROR` (17), `KVM_EXIT_ARM_NISV` (28) and any unknown
  reason fail the machine with a host error. There is no instruction decoder:
  with `KVM_CAP_ARM_NISV_TO_USER` disabled (it needs `KVM_ENABLE_CAP`, which
  XSH does not expose) KVM decodes ordinary guest loads and stores into MMIO
  exits, and a NISV exit is a guest fault the board reports.

PSCI CPU_ON, CPU_OFF and AFFINITY_INFO, and the virtual timer, stay inside
KVM: there is no HVC or WFI exit to answer, no PPI to inject and no guest
entry-point write from the monitor. Every vCPU enters `KVM_RUN` at start; a
stopped secondary vCPU blocks there until the guest's CPU_ON makes it
runnable. M3 verifies that blocking behaviour on the nested host; if a
stopped vCPU's `KVM_RUN` returns instead, the board must wake it on the
`KVM_GET_MP_STATE` change or retry.

Pause uses `linux.kvm_stop`, handing any waiting exit to the board until it
returns false, as the x86 event loop quiesces. Snapshots are a later
milestone: `KVM_GET_REG_LIST` plus ONE_REG for CPU state, the dirty log for
pages and the VGIC device's distributor/redistributor registers.

## Milestones

| Milestone | Outcome | Acceptance |
| --- | --- | --- |
| M1 | board skeleton and run loop: VM, VGIC, RAM slot, vCPU init, MMIO serial, system event | the arm64 probe guest writes its `probe` line over the ns16550a and powers off through PSCI with exit status 0 |
| M2 | GIC SPI lines, PL031, console input, virtual timer | `L-ARM:ABI/interrupt` timer deliveries, serial input/output with line 33, and the `M-ARM` IRQ cases on KVM |
| M3 | SMP and PSCI | 2 and 4 vCPUs come up through CPU_ON; `BOOT-ARM/smp`, `shutdown`, `initramfs`; more than `MAX_VCPUS` refuses as `Unsupported` |
| M4 | virtio-mmio block and vsock | 8 frames, queue notifications over MMIO exits with the EVENT_IDX retry the M-ARM board keeps; `BOOT-ARM/hvf-devices` equivalent, `BLK`, `VQ`, `VSOCK` cases |
| M5 | shutdown/reset, tests and grading | `tests/host/arm64-kvm.xsh` gains a live `/dev/kvm` smoke test; a native Linux arm64 host freezes and grades the L-ARM cases |

Implemented so far, needing no missing XSH operation:
`src/host/kvm_arm64.xsh` (register ids, `kvm_vcpu_init` and `kvm_create_device`
bytes, interface check, exit decode) with `tests/host/arm64-kvm.xsh`, which
runs on every host. Nothing can boot until the operations above exist in XSH.

## Nested Linux arm64 VM on sentry

On 2027-01-01 an Apple M5 Max (`sentry`, macOS 27.3.1, 48 GB) ran Firecracker
v1.19.0 arm64 inside a Virtualization.framework Linux VM and booted a guest
(laputa-systems/ctrs `docs/evidence/xvmm-guest.md`, section "Linux ARM64 KVM
on a Mac"). The outer guest was Virtualization.framework with two vCPUs,
2 GiB, Alpine 3.25.1 and its 7.3.9-0-virt kernel; `/dev/kvm` was present and
reported nVHE mode, a GICv3 and no GICv2 emulation. The inner guest was
Firecracker booting `vmlinux-6.1.155.aarch64` with one vCPU and 256 MiB and
then powering off.

Requirements, from that record:

- `VZGenericPlatformConfiguration.isNestedVirtualizationSupported` is true and
  the configuration sets `isNestedVirtualizationEnabled`;
- the launcher is signed with the `com.apple.security.virtualization`
  entitlement (ad hoc is enough: `codesign -s - --force --entitlements`);
- `VZLinuxBootLoader` takes the raw arm64 kernel `Image`. Alpine's
  `vmlinuz-virt` is an EFI zboot file whose header carries the gzip payload's
  offset and size; `dev/xvmm-nested.xsh kernel` unpacks it;
- run one nested VM at a time on `sentry`, which other lanes use.

`dev/xvmm-nested.xsh` builds and signs the Objective-C launcher
(`dev/nested/vz-run.m`), unpacks the kernel and starts the VM with the serial
console on its standard input and output and optional virtio-mmio disks and a
virtiofs share:

```sh
export TMPDIR="$PWD/.work/tmp"
X="$HOME/.cache/xvmm/release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb/xsh-release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb-aarch64-apple-darwin"
"$X" dev/xvmm-nested.xsh build
"$X" dev/xvmm-nested.xsh check             # prints nested supported=1 on sentry
"$X" dev/xvmm-nested.xsh kernel "$TMPDIR/alpine/boot/vmlinuz-virt" "$TMPDIR/nested/Image"
```

The outer guest image (an Alpine root disk with its kernel and initramfs) is
prepared once outside the repository. The launcher needs the console as
standard input and output, so the operator attaches a FIFO for typing and a
file for the log:

```sh
mkfifo "$TMPDIR/nested/console.in"; exec 3>"$TMPDIR/nested/console.in"
"$X" dev/xvmm-nested.xsh run --kernel "$TMPDIR/nested/Image" --initrd "$TMPDIR/alpine/boot/initramfs-virt" \
  --disk "$TMPDIR/alpine/alpine.raw" --share "$PWD:hostshare" --cpus 2 --memory-mib 2048 \
  --cmdline "console=hvc0" < "$TMPDIR/nested/console.in" > "$TMPDIR/nested/console.log" 2>&1 &
printf 'root\n' >&3
```

Inside the outer guest: confirm `/dev/kvm` exists and `dmesg | grep -i kvm`
shows nVHE and GICv3; mount the share (`mount -t virtiofs hostshare /mnt`);
copy the worktree's `src`, `conformance` (read-only), the pinned fixtures
(`vmlinux-6.1.155.aarch64`, `arm64-initramfs.cpio`, `probe-arm64`) and the
Linux arm64 runtime (`release-07c42cdad` aarch64-musl asset, digest verified
against the release's `SHA256SUMS`); then run `dev/probe.xsh abi-probe` and
the arm64 KVM cases with `XSH_MODULE_PATH` pointing at the tree's `src` and
`conformance/lib:conformance`. The ABI probe refuses unknown host classes
until `dev/probe.xsh` and `conformance/lib/evidence.xsh` name the Linux
arm64 host class (`evidence.owner` maps only `M-ARM` and `L-X86`/`U`), which
is a separate reviewed conformance change.

Nested results are functional evidence only: they never mark an arm64-kvm
case native, never close XVM-1, and say nothing about bare-metal speed. The
GIC and cache behaviour of the nested host also differ from a server host.
