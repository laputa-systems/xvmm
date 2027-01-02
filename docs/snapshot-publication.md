# Snapshot publication API v1

The private control socket implements native snapshot creation, inspection and load on Linux x86_64.
The Apple Silicon Hypervisor.framework backend has no snapshot codec yet; the state it must capture and
restore and the stores it reuses are in [hvf-snapshot.md](hvf-snapshot.md). Start the monitor with `--snapshot-dir PATH` to grant an existing private directory. The client selects a slot and an explicit generation. Native load leaves the machine paused and requires a separate resume. The legacy `/snapshot/create` and `/snapshot/load` requests, their evidence and their error contracts remain distinct. Refuse unsupported replacement before touching either file. A refusal cannot earn successful publication credit.

The monitor pins the directory at startup with a no-follow directory open and checks its owner and mode again on each operation. It resolves single components through Linux `/proc/self/fd` on the retained descriptor. The supervisor controls the startup path and must reserve the directory for cooperating monitors, exclude other writers including legacy path clients, and ensure stable drive backings during capture. Each publisher takes an exclusive nonblocking `fs.lock` on the directory through commit or cleanup. Contention returns 409. First publication uses a no-replace rename. Replacement rechecks the current generation under the lock.

Restored disks use private files unlinked before copying. The board retains only the open handles and the original read-only policy. A restored vsock uses a fresh disconnected listener named `.vsock-<random>` under the grant. Capture refuses live connections and pending packets. A snapshot directory grants no TAP interface, so native load of a machine with network interfaces returns 403. Native RAM uses the same private mapping facility as legacy restore.

## One publication point

Give a snapshot one name. Store the manifest, encoded machine state and full memory image in one regular file. Replacing that name with one same-directory rename switches all three together. Before reading any bytes, match the opened descriptor to a validated directory entry. If successive replacements prevent that match, a reader may reopen up to three times before returning 409. Once admitted, the reader uses the same descriptor throughout and can finish after replacement without retaining a directory of obsolete files.

Independent filenames give a reader two lookup points. Even after syncing both temporary files, a kill between renames can expose old state with new memory. Recovery before the next write cannot protect that reader. Never silently adapt a two-path request to this format. Keep the two-file evaluator as compatibility evidence. Before awarding `L-X86:SNAP/crash` for native publication, independently review the changed oracle, freeze the crash matrix below in a new evaluator epoch under the same ID, and retain the original compatibility result separately. No credit transfers between the two.

## Requests

Use the existing private Unix socket, request size limits and strict JSON decoding. The slot is a single ASCII component matching `[a-z0-9][a-z0-9_-]{0,63}` in a supervisor-granted private snapshot directory. The caller supplies no directory or filename. Reject duplicate, missing, extra and incorrectly typed fields. Serialize create and load with lifecycle transitions.

| Method and path | Complete example body | Required phase | Success |
| --- | --- | --- | --- |
| `PUT /xvmm/v1/snapshots/create` | `{"slot":"base","if_generation":null}` | Paused | 200 with the committed generation |
| `PUT /xvmm/v1/snapshots/load` | `{"slot":"base","generation":"0123456789abcdef0123456789abcdef"}` | Configuring, with no accepted configuration write | 204, machine paused |
| `GET /xvmm/v1/snapshots/base` | No body | Any live control phase | 200 with the verified generation |

The 200 body has exactly one key, for example `{"generation":"0123456789abcdef0123456789abcdef"}`. A generation is a fresh random 128-bit value encoded as 32 lowercase hex digits. Null means create only if absent. Replacement requires the current generation. Load requires an exact generation. A generation is never authorization.

The supervisor must enforce exclusive writer ownership across processes, from the initial slot check through rename and directory sync or completion of failure cleanup. Cancellation cannot transfer ownership while an operation remains in flight. Recheck the prior generation before switching. Reject creation if exclusivity cannot be guaranteed. Published files are immutable. A reader racing publication may see either complete generation.

GET verifies the opened file's ownership, exact extent, versions, generation, both digests and state-to-memory binding. It neither starts a VM nor promises host compatibility. Use the existing fault envelope with a stable machine-readable code for the extension. Return 400 for invalid requests, 403 for denied grants, 404 for absent reads, 409 for phase or generation conflicts, 422 for malformed or incompatible images, 501 for unsupported capabilities and 500 for host I/O failures. A failure after rename but before successful directory sync returns 500 with `publication_uncertain`. A lost response is also ambiguous. Inspect the slot before retrying. GET cannot prove durability after a failed sync or identify which caller published a generation.

Native errors have exactly two string fields, `fault_message` and `code`. An absent slot returns 404. A different generation on load or an unsatisfied create precondition returns 409. Invalid requests and phase conflicts leave the monitor alive. Once a load starts, failure sends the error and ends the monitor with status 1. A failed create leaves the source paused.

| HTTP | Code |
| --- | --- |
| 400 | `invalid_request` |
| 403 | `denied` |
| 404 | `absent` |
| 409 | `conflict` |
| 422 | `malformed` or `incompatible` |
| 500 | `io_error` or `publication_uncertain` |
| 501 | `unsupported` |

## On-disk version 1

Both APIs share the existing `XVMMSTAT` and `block-v1` encoding. The block digest occupies 32 raw bytes, followed by 48 configuration bytes and the 20-byte guest-visible identity.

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

## Ownership and commit

1. Retain the authorized directory descriptor. Use descriptor-relative operations that forbid link traversal. Refuse nonregular files, hard-link aliases and unexpected owners. A pinned reader descriptor with zero links after replacement remains valid. Use a private directory with mode 0700 and files with mode 0600. Never widen the sandbox to obtain storage. If the required primitives are unavailable, return unsupported before modifying a slot.
2. Stop every processor and quiesce device I/O. Capture CPU and platform state through the checked host ABI. Device owners encode only versioned values. Preserve queue cursors, negotiated features, PCI selections, pending interrupts and bounded retries. Refuse live vsock connections and pending work that cannot be represented without draining or changing the source. Never serialize descriptors, mappings or host pointers. A restored vsock starts disconnected. The source remains resumable and paused after success, failure or cancellation while the monitor survives. Release all temporary resources and undo any transient quiescence holds on every exit.

   Require exclusive control of writable backings and stable read-only backings throughout capture. Flush each drive and copy the complete bytes from the already authorized descriptor. Refuse capture if the supervisor cannot guarantee a stable image. The pinned snapshot descriptor retains the exact disk generation for old readers. Stage each restored drive as a private copy with its original read-only policy under a current storage grant. The new board owns those copies. Reclaim them on staging failure and on destruction. Refuse load if the requested resources cannot be isolated.
3. Create an exclusive temporary regular file with a random `.tmp-` prefix name outside the slot grammar in the same directory. Write the image, finalize the manifest, sync the file and check close errors. Before rename a failure leaves the prior slot unchanged. Remove only the writer's own temporary file. Ignore orphan temporary files on reads.
4. Replace the slot with a single atomic rename. Sync its parent directory before reporting success. Never attempt to roll back a published name on a sync error. The source VM remains paused.
5. On load verify both digests, the generation, layout, host compatibility and device bounds before allowing any guest execution. Stage a fresh board with independent writable RAM. Reopen resources only under current grants. Invalid requests and phase conflicts leave the monitor alive. If an admitted load fails, destroy any staged board, deliver the error and exit with status 1. On success transfer ownership once. Require a separate resume request.

Native creation can capture drives through their open descriptors and republish a restored vsock. Legacy capture records the configured pathnames. The supervisor must supply persistent drive and listener paths and exclude symbolic aliases to descriptors or deleted files. Lexical checks cannot establish persistence through arbitrary symlinks.

Legacy creation returns Unsupported before writing either file for anonymous drives and process-local drive or listener names. This includes descriptor directories, standard streams under `/dev`, and process trees under `/proc/self`, `/proc/thread-self` and `/proc/<pid>`, including their root and working-directory links. Use `PATCH /drives/{id}` to give each such drive a persistent backing path before creating a legacy pair. A natively restored vsock still requires native publication because another monitor cannot reuse the directory descriptor in its listener path.

## Independent acceptance

Run `tests/host/snapshot-native.xsh` with the pinned XSH, an absolute `XSH_MODULE_PATH` pointing to `src` and access to x86 KVM. It uses a stopped vCPU and checks image damage, generation conflicts, a retained reader, staging cleanup, anonymous-backing refusal and independent disk copies.

The evaluator's `L-X86:SNAP/crash` runs this contract through `conformance/lib/native.xsh`: two paused sources with distinct CPU, UART, RAM and disk nonces; native create, GET and generation preconditions; load paused and explicit resume with all four witnesses; replacement through a held old reader descriptor; stale and absent loads; invalid and denied requests; two racing writers; a lost response resolved by GET; damaged and mixed images; failed-restore reclamation; independent writable clones, including two concurrent restores of one generation with a post-load backing override; injected publication faults; and modeled durable restart, as its frozen transcript states.

First create, replace without interruption, restore and explicitly resume. Require a distinct disk pattern for each generation alongside the CPU, RAM and device nonces. After each interruption restore and resume every surviving generation and check all four witnesses agree. Check the separate source snapshot is byte-for-byte unchanged throughout. Failed setup or a missing continuation witness fails the trial.

Use two images with distinct nonces in registers, RAM and device state. Interrupt the writer at every boundary including short writes, file sync, close, rename and directory sync. Before rename require the prior image or initial absence. After rename require the new complete image on a live filesystem. Simulate power loss before directory sync on a filesystem with crash-atomic rename. For first creation allow absence or the complete new image. For replacement allow only the complete old or new image. After acknowledged success require the new image across restart. Exercise a reader holding the old descriptor, stale replacements, two writers with the same precondition, interrupted responses, denied paths, corrupt lengths, mixed generations and restore failures. Verify source resumability after failed capture, the resumed guest nonce and independent writable copies. Record these separately from the unchanged two-file evaluator.

Dry and injected publications in `L-X86:SNAP/crash` run under `strace`, started by the supervisor outside the sandbox; the trace lives in the harness run directory, which is not mounted in the sandbox. The case parses the trace rather than sampling: the staged file with mode 0600, the pre-staging directory sync, each extent at its offset, file sync, close, one rename (`renameat2` with `RENAME_NOREPLACE` for a new slot, `rename` for replacement) and the final directory sync. Injected EIO and simulated short returns exercise each staged write, the file sync, the close, the rename and the directory sync; the trace must show the fault receipt. Selected RAM chunks, not every chunk, take the kill rows. SIGKILL interrupts the writer before rename at staging, header, state, three RAM chunks, drive, file sync and rename entry, and after rename at the directory sync. A kill at rename entry leaves the same durable state as a kill just after the completed staged close, and the header kill leaves the empty staged file an open kill would leave: `strace` counts `when=` per tracee, and the sandbox helper and the runtime loader also open and close files, so kills at those two calls would end the helper or loader before publication starts. Close failure itself is exercised by the injected close error. Publication errors keep the monitor alive and the paused source resumes with its own witnesses; every surviving generation is restored and resumed after its fault row. A failed load ends the monitor with status 1 and leaves no staging name or listener behind.

There is no crash-atomic filesystem in the sandbox, so the power-loss rows are a model of the permitted durable outcomes built from the verified trace and never proof of physical persistence: before rename only the baseline may survive, between rename and directory sync either the baseline or the complete new image, and after an acknowledged directory sync only the new image. Each surviving image is replayed into a fresh grant directory, verified byte for byte and resumed with the four witnesses.
