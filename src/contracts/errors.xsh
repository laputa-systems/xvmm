##! The failures a part of the monitor reports to its caller.

## Unsupported: recognized and refused. Invalid: the request or image is malformed.
## State: valid, but not now. Guest: the guest broke a device protocol. Host: the
## host refused an operation.
export error VmmError = Unsupported | Invalid | State | Guest | Host
