# Snapshot publication API v1

This is a proposed XVMM extension for the private control socket. The [manifest codec](../src/snapshot/store/manifest.xsh) implements the framing and checks image integrity. No route is enabled. The Firecracker-compatible `/snapshot/create` and `/snapshot/load` paths, their two independent filenames and all existing parity checks remain unchanged. Passing an extension test earns no credit for `L-X86:SNAP/crash`.

## One publication point

Give a snapshot one name. Store the manifest, encoded machine state and full memory image in one regular file. Replacing that name with one same-directory rename switches all three together. A reader opens it once and uses the same descriptor throughout. Readers that opened the previous generation can finish without retaining a directory of obsolete files.

The existing two-path reader can observe old state and new memory between renames, even if both temporary files were synced. A journal requiring recovery before reading cannot protect that reader immediately after a kill. Never silently adapt a two-path request to this format.

## Requests

Use the existing private Unix socket, request size limits and strict JSON decoding. The slot is a single ASCII component matching `[a-z0-9][a-z0-9_-]{0,63}` in a supervisor-granted private snapshot directory. The caller supplies no directory or filename. Reject duplicate, missing, extra and incorrectly typed fields. Serialize create and load with lifecycle transitions.

| Method and path | Complete example body | Required phase | Success |
| --- | --- | --- | --- |
| `PUT /xvmm/v1/snapshots/create` | `{"slot":"base","if_generation":null}` | Paused | 200 with the committed generation |
| `PUT /xvmm/v1/snapshots/load` | `{"slot":"base","generation":"0123456789abcdef0123456789abcdef"}` | Configuring | 204, machine paused |
| `GET /xvmm/v1/snapshots/base` | No body | Any live control phase | 200 with the verified generation |

The 200 body has exactly one key, for example `{"generation":"0123456789abcdef0123456789abcdef"}`. A generation is a fresh random 128-bit value encoded as 32 lowercase hex digits. Null means create only if absent. Replacement requires the current generation. Load requires an exact generation. A generation is never authorization.

The supervisor must enforce exclusive writer ownership across processes, from the initial slot check through rename and directory sync or completion of failure cleanup. Cancellation cannot transfer ownership while an operation remains in flight. Recheck the prior generation before switching. Reject creation if exclusivity cannot be guaranteed. Published files are immutable. A reader racing publication may see either complete generation.

GET verifies the opened file's ownership, exact extent, versions, generation, both digests and state-to-memory binding. It neither starts a VM nor promises host compatibility. Use the existing fault envelope with a stable machine-readable code for the extension. Return 400 for invalid requests, 403 for denied grants, 404 for absent reads, 409 for phase or generation conflicts, 422 for malformed or incompatible images, 501 for unsupported capabilities and 500 for host I/O failures. A failure after rename but before successful directory sync returns 500 with `publication_uncertain`. A lost response is also ambiguous. Inspect the slot before retrying. GET cannot prove durability after a failed sync or identify which caller published a generation.

## On-disk version 1

The fixed 112-byte manifest uses little-endian unsigned integers. Offsets are zero based.

| Bytes | Meaning |
| --- | --- |
| 0–7 | ASCII `XVMMSNAP` |
| 8–11 | Container version 1 |
| 12–15 | Flags, all zero |
| 16–31 | Raw generation |
| 32–39 | Encoded state length S |
| 40–47 | Full memory length M |
| 48–79 | Raw SHA-256 of the M memory bytes |
| 80–111 | Raw SHA-256 of bytes 0–79 followed by the S state bytes |

The state begins at byte 112. Use the existing checksummed `XVMMSTAT` format with its own independent version. Require its memory digest to equal the lowercase hex encoding of bytes 48–79. Memory follows the state immediately, in ascending guest backing-file offset order. Full drive images follow memory in machine drive order. Require exactly `112 + S + M + sum(image lengths)` bytes, with no padding, parent image or trailing data. Check lengths by subtraction against the file size and configured quotas before allocation. Require M to match the validated machine layout. Reject unknown versions, nonzero flags, unsupported device encodings and differential images. The hashes detect damage and mismatched contents. Only load trusted images from the authorized writer.

Each machine drive must match exactly one device record by ID. The `block-v1` record's state starts with the image length as a little-endian u64 and its raw 32-byte SHA-256, followed by the versioned block model state. The manifest's state digest binds those identities. GET and load must verify each image digest and reject missing, duplicate, unreferenced or misordered records. A drive path in machine metadata grants no access and must never be reopened on restore.

### Block queue suffix

The [block codec](../src/snapshot/store/block.xsh) uses exactly 44 bytes after the length and digest. Offsets below start at byte 40 of the device record. Integers are little-endian.

| Relative bytes | Field |
| --- | --- |
| 0 | Version 1 |
| 1 | Ready in bit 0, event index enabled in bit 1, other bits zero |
| 2–3 | Position in the board's pending list, or 65535 for idle |
| 4–11 | Negotiated feature mask |
| 12–19 | Four u16 values for queue size, next available, next used and last settled |
| 20–43 | Three 64-bit register images for the descriptor, driver and device addresses |

Version 1 freezes the block feature mask at 0x20001440 plus VERSION_1, read-only and writeback as applicable. The machine supplies drive policy. A restored device must reconstruct capacity and identity from the staged image and drive ID. A ready block queue must fit guest RAM and have no unfinished synchronous request. Disabled queues can contain partially programmed addresses. Preserve their bits and validate before activation. The transport sets event indexing on activation, so a negotiated feature can precede the queue flag. A pending queue must already be ready and agree with the negotiated flag. In a block-only machine the pending positions must form a permutation starting at zero. Check global order again when supporting other devices.

### MMIO block window

The [window codec](../src/snapshot/store/window.xsh) is a separate 19-byte host proof. Its first three bytes hold version 1, device status and interrupt bits. Four little-endian u32 fields follow in order, holding the offered page, accepted page, selected queue and generation. The decoded block suffix supplies the queue and accepted feature mask. The caller supplies the device type and offered features. The container has no transport section yet. Appending the window to a block suffix would violate its exact length.

Before FEATURES_OK, the queue must still have its reset values. Before DRIVER_OK, the cursors must be zero and there can be no pending work. Activation applies the accepted EVENT_IDX bit. FAILED can preserve earlier states, while NEEDS_RESET requires that activation was attempted. The host test checks register reads and valid transitions through activation, failure and reset.

### Checking the format

`inspect` takes exactly 112 bytes, the descriptor's extent and three byte limits. Call it before allocating the state buffer. The returned sizes are unverified until the digests match. `verify` is an in-memory check for bounded fixtures. It requires the entire image to be available already. It checks the nested state checksum and processor layout, RAM length and binding, each ordered block image, queue suffixes and pending positions. It refuses network and vsock configurations. Transport state, processor compatibility, authorization and durable publication require separate evidence.

Run the controls from the readiness checkout on Threadripper. The first module directory supplies the reviewed state codec, queues and devices at the [XV0 checkpoint](roadmap.md#status). The readiness checkout alone has stubs. A clean recovery clone of the same revision can replace `subject`.

```sh
(
  set -eu
  subject="$HOME/repos/laputa-systems/xvmm/.work/tmp/requal"
  test "$(git -C "$subject" rev-parse HEAD)" = 8a5d391e1ebc58e51321fc43bd154a69fb2b9f7d
  test -z "$(git -C "$subject" status --porcelain)"
  runtime="$HOME/.cache/xvmm/runtime-1037091d82cda3f0/xsh"
  printf '%s  %s\n' 1037091d82cda3f075164ab4334c4aacf0bcc9deec37be4505e95117a985c195 "$runtime" | sha256sum -c -
  mkdir -p .work/tmp
  export TMPDIR="$PWD/.work/tmp" XSH_MODULE_PATH="$subject/src:$PWD/src"
  agent-admit --memory-max 128M --pids-max 32 --wait 15s -- timeout 10 "$runtime" tests/host/block-state.xsh
  agent-admit --memory-max 128M --pids-max 32 --wait 15s -- timeout 10 "$runtime" tests/host/window-state.xsh
  agent-admit --memory-max 128M --pids-max 32 --wait 15s -- timeout 10 "$runtime" tests/host/manifest.xsh
)
```

The test holds a rooted stream across a rename in a private directory. It exercises refusal to overwrite, replacement, directory sync and symlink rejection. It cannot establish crash durability. In the pinned XSH, `FsRoot.read_regular` returns same-descriptor metadata but caps reads at 16 MiB. `read_chunks` streams from one descriptor without returning that metadata. `fs.open_file` takes a host path. [rooted_write_atomic](https://github.com/laputa-systems/xsh/blob/3143553a3b6d9ba3f96e0e888cb3712c2c1b0455/src/modules/fs.rs#L973-L1016) drops the file without checking close and reports the same error kind for failures on either side of rename. The test uses it only to stage disposable fixtures. Keep publication disabled until the supervisor and runtime can meet the full contract below.

## Ownership and commit

1. Retain the authorized directory descriptor. Use descriptor-relative operations that forbid link traversal. Refuse nonregular files, hard-link aliases and unexpected owners. A pinned reader descriptor with zero links after replacement remains valid. Use a private directory with mode 0700 and files with mode 0600. Never widen the sandbox to obtain storage. If the required primitives are unavailable, return unsupported before modifying a slot.
2. Stop every processor and quiesce device I/O. Capture CPU and platform state through the checked host ABI. Device owners encode only versioned values. Preserve queue cursors, negotiated features, PCI selections, pending interrupts and bounded retries. Refuse live vsock connections and pending work that cannot be represented without draining or changing the source. Never serialize descriptors, mappings or host pointers. A restored vsock starts disconnected. The source remains resumable and paused after success, failure or cancellation while the monitor survives. Release all temporary resources and undo any transient quiescence holds on every exit.

   Require exclusive control of writable backings and stable read-only backings throughout capture. Flush each drive and copy the complete bytes from the already authorized descriptor. Refuse capture if the supervisor cannot guarantee a stable image. The pinned snapshot descriptor retains the exact disk generation for old readers. Stage each restored drive as a private copy with its original read-only policy under a current storage grant. The new board owns those copies. Reclaim them on staging failure and on destruction. Refuse load if the requested resources cannot be isolated.
3. Create an exclusive temporary regular file with a random `.tmp-` prefix name outside the slot grammar in the same directory. Write the image, finalize the manifest, sync the file and check close errors. Before rename a failure leaves the prior slot unchanged. Remove only the writer's own temporary file. Ignore orphan temporary files on reads.
4. Replace the slot with a single atomic rename. Sync its parent directory before reporting success. Never attempt to roll back a published name on a sync error. The source VM remains paused.
5. On load verify both digests, the generation, layout, host compatibility and device bounds before allowing any guest execution. Stage a fresh board with independent writable RAM. Reopen resources only under current grants. On error destroy the staged board and leave the monitor configuring. On success transfer ownership once. Require a separate resume request.

## Independent acceptance

Use two images with distinct nonces in registers, RAM and device state. Interrupt the writer at every boundary including short writes, file sync, close, rename and directory sync. Before rename require the prior image or initial absence. After rename require the new complete image on a live filesystem. Simulate power loss before directory sync on a filesystem with crash-atomic rename. For first creation allow absence or the complete new image. For replacement allow only the complete old or new image. After acknowledged success require the new image across restart. Exercise a reader holding the old descriptor, stale replacements, two writers with the same precondition, interrupted responses, denied paths, corrupt lengths, mixed generations and restore failures. Verify source resumability after failed capture, the resumed guest nonce and independent writable copies. Record these separately from the unchanged two-file evaluator.
