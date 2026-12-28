# Snapshot publication API v1

This is a proposed XVMM extension for the private control socket. No route is enabled. The Firecracker-compatible `/snapshot/create` and `/snapshot/load` paths, their two independent filenames and all existing parity checks remain unchanged. Passing an extension test earns no credit for `L-X86:SNAP/crash`.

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

The 200 body has exactly one key, for example `{"generation":"0123456789abcdef0123456789abcdef"}`. A generation is a fresh random 128-bit value encoded as 32 lowercase hex digits. Null means create only if absent. Replacement requires the current generation. Load requires an exact generation. Compare under exclusive writer ownership, including across processes. If the supervisor cannot enforce one writer for the directory, refuse creation. Recheck the prior generation before switching. Readers may race a writer and see either complete generation. A generation is never authorization.

Use the existing fault envelope with a stable machine-readable code for the extension. Return 400 for invalid requests, 403 for denied grants, 404 for absent reads, 409 for phase or generation conflicts, 422 for malformed or incompatible images and 500 for host I/O failures. A failure after rename but before successful directory sync returns 500 with `publication_uncertain`. A lost response is also ambiguous. Inspect the slot before retrying. A visible generation alone cannot prove durability after a failed sync.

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

The state begins at byte 112. Use the existing checksummed `XVMMSTAT` format with its own independent version. Require its memory digest to equal the lowercase hex encoding of bytes 48–79. Memory follows the state immediately, in ascending guest backing-file offset order. Require exactly `112 + S + M` bytes, with no padding, external references to parent memory or trailing data. Check lengths by subtraction against the file size and configured quotas before allocation. Require M to match the validated machine layout. Reject unknown versions, nonzero flags, unsupported device encodings and differential images. The hashes detect damage and mismatched contents. Only load trusted images from the authorized writer.

## Ownership and commit

1. Retain the authorized directory descriptor. Use descriptor-relative operations that forbid link traversal and refuse nonregular files, aliases and unexpected owners. Use a private directory with mode 0700 and files with mode 0600. Never widen the sandbox to obtain storage. If the required primitives are unavailable, return unsupported before modifying a slot.
2. Stop every processor and quiesce device I/O. Flush writable disks. Capture CPU and platform state through the checked host ABI. Device owners encode only versioned values. Preserve queue cursors, negotiated features, PCI selections, pending interrupts and bounded retries. Drain or encode pending network work, otherwise refuse. Disconnect vsock peers under the existing reset contract. Never serialize descriptors, mappings or host pointers. A disk reference requires a separately authorized, consistent backing image.
3. Create an exclusive temporary regular file in the same directory. Write the image, finalize the manifest, sync the file and check close errors. Before rename a failure leaves the prior slot unchanged. Remove only the writer's own temporary file. Ignore orphan temporary files on reads.
4. Replace the slot with a single atomic rename. Sync its parent directory before reporting success. Never attempt to roll back a published name on a sync error. The source VM remains paused.
5. On load verify both digests, the generation, layout, host compatibility and device bounds before allowing any guest execution. Stage a fresh board with independent writable RAM. Reopen resources only under current grants. On error destroy the staged board and leave the monitor configuring. On success transfer ownership once. Require a separate resume request.

## Independent acceptance

Use two images with distinct nonces in registers, RAM and device state. Interrupt the writer at every boundary including short writes, file sync, close, rename and directory sync. Before rename require the prior image or initial absence. After rename require the new complete image on a live filesystem. After a simulated power loss before directory sync require an old or new complete image on a filesystem that guarantees that behavior. After acknowledged success require the new image across restart. Exercise a reader holding the old descriptor, stale replacements, two writers with the same precondition, interrupted responses, denied paths, corrupt lengths, mixed generations and restore failures. Verify the resumed guest nonce and independent writable copies. Record these separately from the unchanged two-file evaluator.
