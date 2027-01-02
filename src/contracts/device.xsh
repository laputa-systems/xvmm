##! What the board exchanges with a device model.
##!
##! A device model is a value and functions over it: a function takes the state,
##! returns the new state and names what the board must do. Only the board
##! raises interrupts and only device hosts touch files or sockets.

## The result of a guest access. value holds the bytes of a read. line_level
## changes the interrupt line of the device; null leaves it.
export type Access[S] = {state: S, value: Bytes = b"", line_level: Bool? = null, output: Bytes = b"", action: Action}

## What the guest asked the machine to do.
export enum Action { Continue, Reset, Shutdown, PowerOff }

## A descriptor the device waits for and the unix.poll_fds events it needs.
export type Interest = {fd: Int, events: List[Str]}
