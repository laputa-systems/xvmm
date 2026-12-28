##! What each API request means. This module decides; the event loop performs.

use api.http
use contracts.errors
use contracts.machine
use lifecycle.log

## The lifecycle the API reports.
export enum Phase { Configuring, Running, Paused }

## All the API knows. machine is final once the phase leaves Configuring.
export type Control = {id: Str, phase: Phase, machine: machine.Machine}

## PUT /snapshot/create.
export type SnapshotFiles = {state: Path, memory: Path, differential: Bool}

## Unsupported backends must fail as loads before any path is opened.
export enum MemoryBackend { File, Uffd, SharedMemfd }

## PUT /snapshot/load.
export type LoadFiles = {state: Path, memory: Path, resume: Bool, track_dirty_pages: Bool, backend: MemoryBackend = File}

## A drive whose host file a running guest continues on.
export type DriveChange = {id: Str, path: Path}

## PUT /logger. Null leaves that part as it is.
export type LogChange = {path: Path?, level: log.Level?, show_level: Bool? = null, show_origin: Bool? = null}

## Work only the event loop can do.
export enum Effect {
  Start,
  Pause,
  Resume,
  ChangeLog(LogChange),
  Create(SnapshotFiles),
  Load(LoadFiles),
  ReplaceDrive(DriveChange),
}

## The answer, or the work that comes before it.
export enum Decision { Reply(http.Response), Perform(Effect) }

## The control state after a request and what to do now.
export type Handled = {control: Control, decision: Decision}

## The control state after an effect and the answer to its request. ends stops
## the monitor with status 1 once the answer is sent.
export type Completed = {control: Control, response: http.Response, ends: Bool = false}

## Decides one request. A kernel, initial disk or drive file that cannot be
## opened is refused here, before the machine starts. An interface is only
## described; its TAP is opened with the start.
export proc handle(_control: Control, _request: http.Request) -> Result[Handled, Error] {
  Err(errors.VmmError.Unsupported("the HTTP API"))
}

## Turns the outcome of an effect into the new phase and the answer. failure
## is the message of the error that stopped the effect: the phase stays, the
## answer is 400 with a fault_message, and a failed load also ends the monitor.
export pure completed(_control: Control, _effect: Effect, _failure: Str?) -> Result[Completed, Error] {
  Err(errors.VmmError.Unsupported("the HTTP API"))
}
