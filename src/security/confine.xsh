##! Gives up every privilege the monitor does not need once its files are open.

use contracts.errors

## What the machine legitimately needs after start.
export type Grant = {api: Bool, network: Bool, vsock: Bool, snapshots: Bool}

## The classic BPF program that allows the system calls of a grant and kills the
## process on any other. Only the monitor's own thread group may be signaled.
export pure filter(_grant: Grant, _thread_group: Int) -> Result[Bytes, Error] {
  Err(errors.VmmError.Unsupported("confinement"))
}

## Applies no_new_privs and, once filter supplies one, the filter to every
## thread. Pass process.current_pid() to filter at installation. There is no way back.
export proc enter(_grant: Grant) -> Result[Unit, Error] { linux.set_no_new_privs() }
