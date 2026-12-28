##! The failures a part of the monitor reports to its caller.

## Unsupported: recognized and refused. Invalid: the request or image is malformed.
## State: valid, but not now. Guest: the guest broke a device protocol. Host: the
## host refused an operation.
export error VmmError = Unsupported | Invalid | State | Guest | Host

## A failed build or device opening and the release attempts that also failed.
## source is the failure that stopped the step; cleanup holds every release
## failure in the order they were tried. Pinned means guest memory was
## registered and the pinned runtime keeps it mapped until the process ends, so
## the monitor must stop instead of retrying. Unreleased means a release step
## failed after a failure that can be retried.
export error BuildFailure =
  Pinned(message: Str, source: Error, cleanup: List[Error]) |
  Unreleased(message: Str, source: Error, cleanup: List[Error])

## The text of a failed step and its failed releases.
export pure combined(source: Error, cleanup: List[Error]) -> Str {
  let released = [failure.message for failure in cleanup]
  if released.is_empty() { source.message } else { f"{source.message}; releasing failed: {released.join(", ")}" }
}
