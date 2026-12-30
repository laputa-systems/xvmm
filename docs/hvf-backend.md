# Hypervisor.framework backend interface

XVMM's Apple Silicon backend (`src/platform/hvf/`, unit `arm64-hvf`, 178 `M-ARM` IDs) runs on an XSH interface over Hypervisor.framework. The owner directed XSH to open that upstream capability workstream on 2026-12-30; this is the minimal surface XVMM needs and the rules XSH must enforce fail-closed. No published XSH release provides it yet.

## Module and error conventions

- A built-in `darwin.hv` module, fail-closed on every other host: calling it where Hypervisor.framework is unavailable returns an explicit unsupported error, so `M-ARM:ABI/missing-capability` and `M-ARM:ABI/entitlement-refusal` grade distinctly.
- `Vm` and `Vcpu` are opaque `Int` handles owned by XSH, not file descriptors; XSH owns the `hv_vm_t` and `hv_vcpu_t` objects and the run threads.
- Distinct error values: `Denied` (no `com.apple.security.hypervisor` entitlement or `hv_vm_create` refused), `Unsupported` (feature absent on this host or macOS version, such as no GIC), `Invalid` (bad alignment, size, overlap or unknown register).

## Run and exit loop

XVMM's monitor is a single-threaded poll loop that owns all VM state. `hv_vcpu_run` blocks and must run on the thread that created the vCPU, so XSH owns one host thread per vCPU and exposes the exits as a pollable descriptor, mirroring `kvm_run`/`kvm_exit_fd`/`kvm_take_exit`/`kvm_stop` in [src/host/kvm.xsh](../src/host/kvm.xsh):

- `resume(vcpu)`: non-blocking; starts or arms the vCPU thread.
- `exited(vcpu)`: a descriptor that becomes readable when the vCPU has an exit.
- `take_exit(vcpu)`: returns the exit once and clears it, so the vCPU can resume again.
- `stop(vm)`: calls `hv_vcpus_exit` for every vCPU; the exit reports `Canceled`. Needed for cancel, pause and reset while running.
- An exit carries at least the reason (`Canceled` or `Exception`), the syndrome (ESR), the faulting virtual address (FAR) and the faulting physical address (HPFAR/PA) for MMIO. HVC/PSCI, WFI, MMIO and stage-2 aborts all arrive as exceptions that XVMM decodes.

## Minimal primitives, in order

1. VM lifecycle: `vm_create() -> Vm` (one VM per process; fail-closed when entitlements are refused), `vm_destroy(vm)`, `max_vcpu_count()`, `page_size()` (16 KiB on Apple Silicon).
2. Memory: `vm_map(vm, map: SharedMap, offset, length, ipa, perms: {read, write, exec})` and `vm_unmap(vm, ipa, length)`. Taking the `SharedMap` keeps host addresses out of XSH and matches [src/memory/guest.xsh](../src/memory/guest.xsh).
3. vCPUs: `vcpu_create(vm) -> Vcpu`, `vcpu_destroy(vcpu)`.
4. Run and exit as above.
5. Registers: typed get/set for `HV_REG_*` (X0–X30, PC, CPSR, FPCR, FPSR), SIMD/FP Q0–Q31 (`hv_vcpu_get/set_simd_fp_reg`) and `HV_SYS_REG_*` with an enumerable list of exposed ids (read-only registers such as CNTVCT_EL0 refuse on set). Also `set_pending_interrupt(vcpu, irq, level)`, the virtual timer mask and offset (or CNTV/CNTP registers with mask helpers), and optional `get_exec_time(vcpu)`.
6. GIC, when this host supports it: `hv_gic_config` (distributor and redistributor base and size for the DTB), `gic_create`/`gic_destroy(vm)`, `set_spi(vm, intid, level)`, `set_irq(vm, intid, level)`. Report the interface as `Unsupported` when it is unreachable, so ABI, RAM and provenance cases can still grade but boot, IRQ and device cases wait. The timer path must be settled with the same release (CNTV/CNTP sysregs plus the virtual timer mask/offset).

## Fail-closed rules

- IPA, host offset and length are multiples of `page_size()`; length is positive; no wrap, no overlapping IPAs and no duplicated host range.
- Unknown register ids fail; writing a read-only sysreg fails.
- `resume` on a vCPU with an untaken exit fails, as the KVM interface does; XVMM relies on it.
- `vcpu_destroy` on a running vCPU stops it first; `vm_destroy` destroys any remaining vCPUs.

## What XVMM builds on it

`src/host/hvf.xsh` implements the same typed surface as `src/host/kvm.xsh`; `src/boot/arm64/` adds DTB emission, Image and initramfs direct boot and PSCI over HVC exits; `src/main.xsh` dispatches by host. The `M-ARM` units follow the `L-ARM` order: ABI (11), RAM (9) and provenance (8), CFG (18) and API (36), boot (11), IRQ (8), VQ (11), block (13), net (2) and vsock (10), snapshot (28), security (13). All 178 `M-ARM` IDs stay required; nothing grades until a reviewed epoch pins a release that provides these operations.
