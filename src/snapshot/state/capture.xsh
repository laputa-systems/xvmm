##! Moves processor and platform state between KVM and the format's types. Every
##! processor must be stopped.

use contracts.errors
use host.kvm
use snapshot.state.format

## Reads every processor.
export proc processors(_vm: kvm.Vm) -> Result[List[format.Processor], Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Reads the interrupt controllers, the timer and the clock.
export proc platform(_vm: kvm.Vm) -> Result[format.Platform, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Refuses a state this host's processors or KVM cannot continue.
export proc require_compatible(_vm: kvm.Vm, _state: format.State) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Writes the state into a VM that has the same number of processors.
export proc restore(_vm: kvm.Vm, _state: format.State) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}
