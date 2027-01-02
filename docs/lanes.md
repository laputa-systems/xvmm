# Working in a lane

For the agent that owns a [ticket](../work/tickets/). The frozen [conformance plan](../conformance/plan.json) binds cases and evaluator safeguards, not the open-work queue. The coordinator's commands are at the end.

## The loop

1. Your brief names a tree, the paths you may change and the open case IDs. Work only in that tree. Change nothing outside those paths: one byte elsewhere makes the whole lane worthless.
2. Set up the shell once: `cd TREE && mkdir -p .work/tmp && export TMPDIR="$PWD/.work/tmp" XVMM_KVM_HOST=threadripper`. On the KVM host itself leave `XVMM_KVM_HOST` unset.
3. Read the interface of every file you own. The `##` comments are the contract and the exported names and types are fixed, because other units call them. Then read [the contracts](../src/contracts), and the callers in `src/lifecycle`. The coordinator permits defaulted internal state on the vsock device and its connections for protocol phases, pending packets, ports and credit. Keep all existing fields and callers valid and report the additions for review.
4. Pick one open case and run it. The second form plays every case of the unit.

   ```sh
   bootstrap/buildlib-tasks conformance/case.xsh VQ/split
   bootstrap/buildlib-tasks conformance/case.xsh memory-queue
   ```

5. Read the difference, change the code, run it again. Commit as soon as a case newly matches and none of the unit is lost: `feat(api): parse the request line`. At most 72 characters, lowercase, imperative.
6. Before handoff, run `bootstrap/buildlib-tasks conformance/case.xsh UNIT UNIT UNIT` in one process. Serialize qualification batches on the host. Report every remaining failure and preserve the first result. Commit the scoped change and check that `git status --short` is empty. Only the coordinator publishes campaign main.

The script checks the types of all sources first and prints the errors, so run it after every edit. It takes about seven seconds. A line `-` was expected and is missing, a line `+` was printed instead. `the monitor said` shows standard error of the monitor.

Stop and report instead of guessing when a case needs a change outside your paths, when the contract of an interface cannot hold, or when two different attempts at one case brought nothing new. Say which case, what you saw and what you tried. A case you cannot earn is an honest result.

## What does not count

The reviewer reads every line and rejects a lane that does one of these.

- Code that looks at what a case expects: a printed constant from a transcript, a test for a case's input, a branch that only the test guest takes.
- Another program doing the work, or anything but `.xsh` below `src`.
- A refusal turned into silent acceptance. What is not supported is refused with `Unsupported`; what is malformed with `Invalid`.
- A check of guest input left out because no case reaches it. Every address, length, index and count from a guest or a file is hostile and may change while you read it. Read a field once, check it, use the copy.
- Loops or allocations whose size the guest chooses without a limit.
- Files, sockets or mappings that stay open on an error path.
- Tuning for speed, helpers without a second caller, options nobody asked for, comments that repeat the code.

## How a case works

`conformance/cases/FAMILY.xsh` describes what is done to the monitor, `conformance/lib` holds the steps and `conformance/expected.json` the transcript. Most transcripts come from Firecracker v1.19.0; those of `conformance/contract.json` were written from [the parity contract](parity.md). A case whose expected value differs on one grading host carries a `hosts` map in `expected.json` naming that host's transcript; the other hosts use `transcript`.

The test guest runs a list of operations. A result line is `INDEX=VALUE`, where INDEX is the hexadecimal position of the operation in the list: `2a=01` is what operation 42 read. `guest/probe.c` defines every operation. `U` cases call your module directly through a program in `conformance/units`, so their transcript shows returned values and `Unsupported`, `Invalid`, `State`, `Guest` or `Host`.

When a transcript does not say why, read how the reference does it: `git clone --depth 1 --branch v1.19.0 https://github.com/firecracker-microvm/firecracker .work/tmp/firecracker`. Take the behavior, not the code. That clone and the Linux headers on the KVM host are the sources; do not use web tools, which end your run in some harnesses.

## How the monitor works

Configuration files are regular files of at most 1 MiB. Resolve input symlinks before the nonblocking regular-file open. The runtime checks the descriptor. Block devices need separate runtime support. Logs use a single regular file handle for truncation and subsequent writes and reject a final symlink. Carry both logger display flags into the event loop.

Represent unsupported memory backends as typed load requests. The event loop rejects them before opening any path, then completes the failed load and stops with status 1. Drain a terminal response with a finite deadline. A disconnected or stalled client must never prevent shutdown.

One thread owns all state. `src/lifecycle/events.xsh` waits for processor exits, the console, the API and device descriptors. Processors run in the kernel and stop with an `Exit`. `board.xsh` routes an access to a port or device, `bus.xsh` to a register window or PCI function, and `devices.xsh` to a model.

A model is a value and functions over it. A function takes the state and returns the new state with what the board has to do. It never raises an interrupt itself. `Err` from a model stops the machine, so guest mistakes must not become `Err` where the contract says so.

Guest RAM is a shared mapping behind `memory.guest`. There are no host addresses in XSH.

## XSH

XSH is not any language you know. `bootstrap/xsht guide` prints the language in fifteen minutes of reading; do that first. `bootstrap/xsht api module:json`, `api method:Bytes.find` or `api summary` answer questions about the library; never guess a name. The runtime of the campaign has more operations than the released one. Ask it with `ssh "$XVMM_KVM_HOST" '.cache/xvmm/runtime-*/xsht api module:linux.kvm_run'`.

What costs others the most time:

- Integers are decimal only; write the hexadecimal value in a comment. They have 64 bits, are signed and overflow is an error. `value.bit_and(mask)`, `bit_or` and `clear_bits` need values that are not negative. There are no shifts: multiply and divide by powers of two. An address of 2^63 or more needs `bytes.unpack_signed`.
- `bytes.unpack_le(data, width, offset: n)?` reads up to 8 bytes unsigned and fails when they are missing. `bytes.unpack_signed(data, offset, width, "little")?` has another order. `bytes.pack_le(value, width)?` refuses negative values.
- `Bytes` have no `[i]`; use `data[i..i + 1]`. A string has `byte_len()`.
- Bindings of `let` never change; `var` ones do. Values are immutable: `{...state, field: value}`.
- `match` ends with `else => …`. A `fail` or `return` in a value arm needs braces. `else` stands on the line of the closing brace.
- Negation is `!`; `not` exists only in `not in`. Mixing `and` with `or` needs parentheses.
- `return X if cond`, `fail X unless cond`, `continue if cond`, but `break when cond`.
- `pure` functions cannot call `proc`. A `proc` whose last expression is a value returns `Result[T]`; an exported one spells `Result[T, Error]`. Unused results need `let _ =`.
- An error is `Err(errors.VmmError.Invalid("why"))` and is matched as `Err(errors.VmmError.Invalid {..})`.
- Every `export` has a `##` line above it, every module starts with `##!`, and nothing else uses `##`.
- Names may not repeat a library module or a keyword: not `json`, `path`, `net`, `linux`, `run`, `loop`, `match`, `type`, `until`, `stream`, `retry`.
- Record types need a name before they stand in a signature. `T(field:)` is short for `T(field: field)`; in a plain record write the bare `field`.
- `@collect { … }` inside a list can crash the compiler with `fresh list splice`. Bind the `collect` to a `let` first.
- `{{` and `}}` are braces in an f-string. A `$` in a plain string is an error.
- Unused parameters start with an underscore; remove it when you use them.

## Units

What the reference does that its transcripts do not explain. Numbers are hexadecimal where they start with 0x.

**boot-x86.** `asterinas`, `smp2` and `smp4` need ACPI tables in RAM before the kernel starts. The reference puts the RSDP at 0xe0000 (`layout.SYSTEM_END`), where a PVH guest looks for it, and names it in `acpi_rsdp_addr` of the boot parameters. An XSDT, FADT, MADT and DSDT belong between 0x9fc00 and 0xe0000, which the memory map already calls reserved; the cases compare that map, so keep it. The MADT lists one local APIC per processor and the I/O APIC at 0xfec00000 with base 0. Every checksum must be right. With ACPI, Linux finds the first serial port only through the DSDT, which therefore describes COM1 and the keyboard controller in AML as the reference does; without them the console stays silent.

**serial-irq.** The transmitter interrupt is latched. While it is enabled, a written byte or a write of the enable register sets it; reading the interrupt identification returns it once and clears it, unless received data is the reason returned; turning it off does not clear it. In loopback a written byte comes back as input and what the host types is lost. The guest can fill the input there too, so the limit of 64 bytes holds for every way in. The probe prints every result over the same port, which sets it again. Line control starts at 3.

**memory-queue.** A malformed queue never fails the machine. The specification's checks come first: size a power of two up to the maximum, descriptor table aligned to 16, driver ring to 2, device ring to 4, all in RAM. Indexes count modulo 65536. Publish the used entry before the index, with `fence` between them, and read the available index before the ring entry. After asking for a notification, look at the available index once more: a request published just before would otherwise wait for ever.

**api.** Status codes and bodies are compared by status, schema and whether `fault_message` is there, not by its words. Errors of the HTTP layer are 400 with another body than `fault_message`. Requests arrive in pieces of any size, and several may arrive at once. Kernel, initial disk and drive files are opened when they are configured, and a missing one is refused then. A configuration file without `machine-config` gets 1 processor and 128 MiB; without `drives` it is refused; duplicate fields are refused. A second drive with the same ID replaces the first; two root drives are refused. `main.xsh` opens what the arguments name and chooses the exit status; `arguments.xsh` only reads words, and what it refuses ends with 153. The socket file exists already: refuse to start. A failed snapshot load after its body was understood answers 400 and ends the monitor with status 1.

**state.** The format is ours; nothing is compared with Firecracker. The digest covers the payload. `decode` refuses everything it does not know completely, also bytes after the end. `state` owns `format.xsh` only.

**confinement.** Once `filter` returns a program, `enter` installs it on every thread. The monitor still needs ioctl, futex, tgkill, sendto, recvfrom, mmap, munmap and kcmp after start, besides reads, writes, polling and closing. Find missing ones with `strace -f` on the KVM host. The process has threads before `enter` runs, and each needs `no_new_privs` too. No case may pass because the filter allows everything.

**block.** Without a file change the features are 0x20001440: event indexes, block size, topology and multiqueue; 0x200 is added for a `Writeback` cache and 0x20 for a read-only drive. The used length counts the data the device wrote plus the status byte. A chain that is no request (header writable, too short, status not writable, wrong direction, not a multiple of 512, beyond the end) is finished with length 0 and nothing is written to it. Data outside RAM or a write to a read-only drive gives status 1, an unknown type status 2. The identity needs 20 bytes. A flush may come without a data buffer and always reaches the disk. An index outside the table stops the queue for good. Open regular-file backing through `host.files`. Raw host block devices remain unsupported. A chain with `terminated == false` exhausted the walk while NEXT was set. Complete it with zero length before accessing any payload, even when the last copied buffer resembles a valid status buffer.

Bound each notification and host event to at most one queue's capacity per queue. The board revisits a queue after a full batch so it can rearm EVENT_IDX. It keeps one pending notification per queue, gives other event sources a turn between batches, retains pending work across pause and discards it on reset. Snapshot must preserve or reconstruct pending work on restore.

After validating the queues, the board calls `nic.activate` with the driver's accepted feature mask. Configure TAP offloads before returning success. Failure requests transport reset. Keep `Nic.accepted` null until success and after reset. Zero is a valid negotiated mask. PCI must supply the mask and implement `space.active` so host events and retries stop on failure or reset.

**net.** Features are 0x2000dda3. The TAP carries a 12-byte header before each frame. A malformed transmit chain is finished with length 0. Which receive chains are too short to use depends on the accepted features, see `minimum_rx_buffer_size` in the reference; such a chain is finished with length 0.

**vsock.** The device has type 19 and three queues. A host program connects to the Unix socket and writes `CONNECT port\n`; it gets `OK port\n`. The guest reaches `PATH_PORT` on the host. After a restore the event queue carries a transport reset. Credit is per connection: never send more than the peer's free buffer.

**pci.** The host bridge at 0:0 has ID 0x0d578086, the first device sits at 0:1.0 with ID 0x10421af4. BAR 0 has 64 bits and 0x80000 bytes: common configuration at 0, ISR at 0x2000, device configuration at 0x4000, notification at 0x6000 with multiplier 4, MSI-X table at 0x8000 and pending bits at 0x48000. Capabilities are at 0x40, 0x50, 0x60, 0x70 and 0x84, MSI-X at 0x98. The BAR moves when decoding is turned on again. A masked vector sets its pending bit and is sent when it is unmasked.

**snapshot.** Implement [native single-publication slots](snapshot-publication.md). Create only while paused. Native load stays paused until explicit resume. Preserve the Firecracker path tests separately. Refuse unsafe two-file replacement before mutation. Use owner-only files, validate the memory digest and apply request limits to decoded state. `kvm.supported_cpuid` returns entries without the eight-byte header that `require_features` expects. Open named inputs with `host.files`, which refuses FIFOs and devices without waiting.

**integration.** Every end of the monitor closes its devices, removes its socket and leaves no process. The API must stay responsive while the guest runs.

## For the coordinator

`dev/lanes.xsh` lists its commands when called without any. Keep `.work/` in `.git/info/exclude`. For a new disposable rehearsal only, the first `init` on a machine makes a signing key and asks for its public half in `conformance/reviewers`. Commit that public line in the disposable clone, then repeat `init`. Never copy a trial key into a real campaign.

Run `review evaluator` and give the reviewer its output and the corresponding evaluator tree from the trust repository. The three hashes are the base, head and evaluator. For evaluator approval all three are the evaluator commit. Require the reviewer to return that exact line first, followed by their findings. Check the author and reviewer IDs against the agent sessions outside the checkout and save the report unchanged. Run `approve evaluator AUTHOR REVIEWER FILE`. The coordinator attests to their identities. The signature alone cannot authenticate a worker sharing the coordinator's account.

Version 2 stores one signed review bundle under `store.git/reviews/v2`. Older approvals cannot establish the exact base and head. Keep them for comparison and obtain new reviews. A changed evaluator requires fresh approval. Claims require every case in the unit to be frozen.

For a new campaign or rehearsal, land a reviewed gain after initialization or an epoch. In the coordinator clone run `git merge --ff-only refs/xvmm/main` after landing, then `bootstrap/buildlib-tasks dev/tasks.xsh run preflight`. It requires the landing receipt at the current head, verifies the signed report and compares both complete scores in both directions. An initial grade alone cannot pass. Keep the scratch branch and its origin separate from the product repository.

```sh
bootstrap/buildlib-tasks dev/lanes.xsh status
bootstrap/buildlib-tasks dev/lanes.xsh claim api
bootstrap/buildlib-tasks dev/lanes.xsh grade api
bootstrap/buildlib-tasks dev/lanes.xsh review api
bootstrap/buildlib-tasks dev/lanes.xsh approve api AUTHOR REVIEWER .work/tmp/review-api.md
bootstrap/buildlib-tasks dev/lanes.xsh land api
bootstrap/buildlib-tasks dev/lanes.xsh publish
```

- `ready` is the controller's frozen-case dependency result, not dispatch authority. Select work from [tickets](../work/tickets/) and check their holds, the controller claims and the authorized milestone before claiming. Use the coordinator's current instructions even when a restored clone carries older ones. For XV1 claim one eligible unit at a time.
- `grade` replays all 640 IDs in one to four minutes. Land one lane at a time; the others are rebased and claimed again by their next command.
- Give a fresh reviewer the output of `review UNIT`, a checkout at that head, the diff from the named base and [the questions below](#reviewing-a-lane). Ask a stronger reviewer about `confinement`, `snapshot` and `integration` as well. Judge every finding yourself and have the writer fix confirmed defects. Approve only after the reviewer returns the exact header and a report with no important findings open. Every rebase or edit requires a fresh review.
- Land part of a unit when it gains cases. The unit stays open for the next claim after a new `claim`.
- A lane that loses an earned case is refused. The grader keeps the first result. If a case varies across runs, replay it ten times and resolve the cause before landing.
- For shared contracts, `src/lifecycle` or case corrections, commit the fix on top of published main, merge the landed history, run `review epoch`, obtain the review and run `approve epoch AUTHOR REVIEWER FILE` and `epoch`. It refuses to lose a case. Review and approve the new evaluator as well.
- After two rounds without a gain hand the unit to a stronger agent with the reports so far. After a third, park it with the reason.

## Reviewing a lane

For serial-irq run `tests/host/uart.xsh` to exercise receive priority, acknowledgement and FIFO saturation with loopback on and off. For memory-queue run `tests/host/ring-bounds.xsh`. Firecracker [reserves the final two bytes of both rings](https://github.com/firecracker-microvm/firecracker/blob/2877ca690fcb45557ec9322bd5cca36a5883d941/src/vmm/src/devices/virtio/queue.rs#L300-L314) regardless of event-index negotiation. The driver ring must fit exactly with that word, and a used ring missing it must fail validation.

For a block candidate, run `tests/host/replacement.xsh` on the KVM host. A failed interrupt must retain the old backing and release the candidate. A successful switch must update both machine descriptions and retire only the old file. With net and vsock present, run `tests/host/service.xsh` to check saturated queues, wrap, merged receive recovery and a stalled writer alongside readable input. Run `tests/host/vsock.xsh` for credit, shutdown and connection reuse. Run `tests/host/msi.xsh` on KVM for signed address submission. With PCI and vsock present, run `tests/host/pci.xsh` for indirect access, queue service and reset. Successful PCI activation schedules each ready queue once so work posted before DRIVER_OK needs no further kick. Reset after FAILED or NEEDS_RESET must also release device resources and queued retries.

Use the pinned campaign XSH, a private working directory, a ten-second timeout and absolute XSH_MODULE_PATH entries for the candidate's `src` and the evaluator's `conformance/units/lib`. Run the host tests from the reviewed campaign tree. For x86 boot, run `tests/host/acpi.xsh` to check both root checksums, linked tables, processor bounds and APIC entries. These checks require the corresponding implementations and earn no IDs.

For PCI also run the trusted [subword guest](../tests/host/pci-subword.xsh) from the campaign root on Threadripper. Set `runtime` to the verified campaign XSH, `reference` to the pinned x86 Firecracker executable and `subject` to the clean candidate directory. Use a private TMPDIR. Both monitors must return the same literal transcript. With four bytes selected, narrow reads slice the aligned PCI_CFG register, including through the port path. A read crossing a dword returns all ones. Writes deliver the supplied bytes at the selected BAR offset even from another byte lane.

```sh
(
  set -eu
  unset XVMM_KVM_HOST
  printf '%s  %s\n' 2f356bb4eeb6b2a2d7985825f68d88025a15d61b3018143c641c692de9da7c7a "$reference" | sha256sum -c -
  export XSH_MODULE_PATH="$PWD/conformance/lib:$PWD/conformance"
  agent-admit --class qualification --memory-max 768M --pids-max 128 --wait 120s -- timeout 30 "$runtime" tests/host/pci-subword.xsh -- "$reference" "$subject"
)
```

A partial gain can come to review. Compare the gained and retained IDs, examine every open failure and look for what no case shows. Read this file, the `##` contracts of the changed files, their callers and what the cases of the unit already prove. For every changed function ask:

- Which value can a hostile guest, client or file put here, including the largest and those of 2^63 and more? Which kind of error comes out, and is it the one the contract names?
- What happens when the guest changes memory or an index between two steps? Can a wakeup be lost? Is the order of memory operations that of the reference?
- Is every loop and every allocation bounded?
- Does an error path leave something open or half written?
- Does the behavior follow from the source of the reference, or only from what the test guest happens to print?
- Does a line exist only because a case expects it, or does the change do anything of "What does not count"?

Report defects as important or minor, each with its line, the input or the order of events that shows it, and the smallest fix. Then list what you checked and found right. Do not report style, and do not invent defects to fill a list.
