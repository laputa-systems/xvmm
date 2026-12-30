# Prior art: unkernel and backspin

A survey read on 2026-12-30 from [unkernel](https://github.com/pithings/unkernel), [unkernel.dev](https://unkernel.dev/) and [backspin: Linux durable objects, rewind, branch, diff](https://www.dhruvvakharwala.dev/blogs/backspin-linux-durable-objects-rewind-branch-diff) (19 Dec 2026). Kept for checkpoint-storage ideas; neither project is a runtime or oracle candidate.

## What they are

- **unkernel** (PiThings) builds Linux 7.x as one WebAssembly module with a real MMU; unmodified aarch64 user space runs through **kwemu**, a JIT that compiles hot aarch64 blocks to wasm, with the runtime in Zig compiled to wasm. There is no hypervisor: the kernel is a wasm program inside the host engine (browser or Node) and boots to a shell in under a second.
- **backspin** (D. Vakharwala) runs unkernel machines in Cloudflare Durable Objects or self-hosted Node, giving rewind, branch and diff over a machine's history.

## Checkpoint and delta storage

- Every moment is recorded as content-addressed chunks: 16 KiB memory chunks and 64 KiB disk chunks. A checkpoint is the manifest of chunk digests; identical pages dedupe across checkpoints and machines, and a delta between two moments is the set of differing chunk ids.
- The policy is to checkpoint every ~30 s while in use and before every command, cheap enough that nothing decides when to snapshot. Rewind restores files and processes including memory; branch forks a new machine from any moment; diff reports added, removed and changed files; a frozen moment is shareable as a fork link.
- Reported measurements (self-hosted Node, 3 CPU, 2 GiB): idle checkpoint writes 1.34 MB of a 19.5 MB checkpoint; ~78 MiB per awake machine (about 24 per container); create 3.5–4.5 s; warm exec 5–7 ms; rewind 1.3–2.7 s (restoring a killed process 8/8); branch 3.7–8.2 s; diff 0.5–0.7 s. A checkpoint within ~1 s of an unsynced write waits ~2 s for a kernel thread to park; running `sync` in the guest first took that checkpoint from 2.5 s to 0.27 s.
- Against XVMM: SNAP already has Full and Diff with dirty-page bitmaps (store/pair, store/memory) and a memory digest, but no chunk store keyed by page or block digest. Content-addressed 16 KiB/4 KiB pages would let Full and Diff share storage, make branch and share cheap, and give a stable manifest across hosts. 16 KiB is the Apple Silicon page size, so chunking at the HVF page size keeps arm64 pages whole. The sync-before-checkpoint finding matches the existing flush-before-capture rule and is worth citing next to the diff and Full timing notes.

## Device transport

unkernel has none of the virtio machinery: because the Linux kernel is a wasm module, guest device access is a host function call or linear-memory operation. There are no MMIO exits and no queues to emulate, which removes the device-transport cost and also the device model (disk and net are supplied by the host runtime). For XVMM this is a contrast, not a transport to adopt: the parity target is the Firecracker API and virtio device model on KVM or HVF, and the virtio boundary is where snapshot state (queues in flight) lives.

## Runtime isolation

unkernel isolates the kernel in the wasm sandbox (engine memory safety plus capability-based imports) rather than a hardware MMU or IOMMU boundary. That suits a no-privilege per-tenant kernel in a browser or worker, but it is weaker than KVM or HVF against a hostile guest kernel: there is no second-level translation and no device isolation beyond what the host exposes. It is a separate isolation class, not a backend for XVMM's host isolation (per-thread system call filter, jail, `no_new_privs`).

## Open follow-ups

- Evaluate a content-addressed chunk layer under SNAP Full and Diff (page digest to chunk, manifest of sorted digests) and whether it can share a schema with the V3 snapshot format work.
- Align immutable VM checkpoints and delta restores across Buildlib and mac checkpoint consumption on one manifest schema.
