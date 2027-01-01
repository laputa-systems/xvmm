##! Typed access to Hypervisor.framework through XSH's `darwin.hv_*` operations.
##! The rest of the monitor sees guest addresses, vCPUs and exits, never a
##! framework handle layout. Fail-closed: on a host or build without the
##! capability every call returns Unsupported, and without the hypervisor
##! entitlement a VM creation is Denied.

use boot.arm64.layout
use contracts.errors

## One virtual machine of the process. Hypervisor.framework allows one per process.
export type Vm = {handle: Int}

## One virtual CPU and the descriptor that becomes readable when it has an exit.
export type Vcpu = {handle: Int, exited: Int}

## One exit of a vCPU as the framework reported it.
export type Fault = {syndrome: Int, virtual_address: Int, physical_address: Int}

## Why a vCPU left the guest.
export enum Exit {
  Canceled,
  Exception(Fault),
  VtimerActivated,
  Unknown,
}

# Reports a framework failure as the monitor's error families.
pure translate(operation: Str, problem: Error) -> Error {
  match problem {
    HvError.Denied {message, ..} => errors.VmmError.Unsupported(f"{operation}: Hypervisor.framework denied the request: {message}"),
    HvError.Unsupported {message, ..} => errors.VmmError.Unsupported(f"{operation}: {message}"),
    HvError.Invalid {message, ..} => errors.VmmError.Invalid(f"{operation}: {message}"),
    HvError.Busy {message, ..} => errors.VmmError.State(f"{operation}: {message}"),
    HvError.Closed {message, ..} => errors.VmmError.State(f"{operation}: {message}"),
    else => errors.VmmError.Host(f"{operation}: {problem.message}"),
  }
}

## Whether the host and binary provide the capability: a test VM is created and
## destroyed at once.
export proc available() -> Bool {
  match darwin.hv_vm_create() {
    Ok(handle) => {
      let _ = darwin.hv_vm_destroy(handle)
      true
    }
    Err(_) => false,
  }
}

## How many processors a VM may have.
export proc max_vcpus() -> Result[Int, Error] {
  match darwin.hv_max_vcpu_count() {
    Ok(count) => Ok(count)
    Err(problem) => Err(translate("hv_max_vcpu_count", problem))
  }
}

## The host page size, the alignment of a memory mapping.
export proc page_size() -> Result[Int, Error] {
  match darwin.hv_page_size() {
    Ok(size) => Ok(size)
    Err(problem) => Err(translate("hv_page_size", problem))
  }
}

## Creates the VM of this process.
export proc create() -> Result[Vm, Error] {
  match darwin.hv_vm_create() {
    Ok(handle) => Ok(Vm(handle:))
    Err(problem) => Err(translate("hv_vm_create", problem))
  }
}

## Destroys the VM, releasing its mappings and any vCPU left.
export proc destroy(vm: Vm) -> Result[Unit, Error] {
  match darwin.hv_vm_destroy(vm.handle) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_vm_destroy", problem))
  }
}

## Maps guest memory read, write and execute at an intermediate physical address.
export proc map_memory(vm: Vm, map: SharedMap, offset: Int, length: Int, ipa: Int) -> Result[Unit, Error] {
  match darwin.hv_vm_map(vm.handle, map, offset, length, ipa, {read: true, write: true, exec: true}) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_vm_map", problem))
  }
}

## Removes a guest mapping.
export proc unmap(vm: Vm, ipa: Int, length: Int) -> Result[Unit, Error] {
  match darwin.hv_vm_unmap(vm.handle, ipa, length) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_vm_unmap", problem))
  }
}

## Creates the GICv3 of the VM at the board's distributor and redistributor bases,
## sized for vcpus processors. Must happen before any vCPU is created.
export proc create_gic(vm: Vm, vcpus: Int) -> Result[Unit, Error] {
  let redistributor = layout.redist_address()
  match darwin.hv_gic_config() {
    Ok(config) => {
      match darwin.hv_gic_create(vm.handle, layout.GIC_DIST, redistributor) {
        Ok(_) => Ok(())
        Err(problem) => Err(translate("hv_gic_create", problem))
      }
    }
    Err(problem) => Err(translate("hv_gic_config", problem))
  }
}

## Creates a vCPU and its exit descriptor.
export proc add_vcpu(vm: Vm) -> Result[Vcpu, Error] {
  match darwin.hv_vcpu_create(vm.handle) {
    Ok(handle) => {
      match darwin.hv_exited(handle) {
        Ok(exited) => Ok(Vcpu(handle:, exited:))
        Err(problem) => {
          let _ = darwin.hv_vcpu_destroy(handle)
          Err(translate("hv_exited", problem))
        }
      }
    }
    Err(problem) => Err(translate("hv_vcpu_create", problem))
  }
}

## Destroys a vCPU and closes the exit descriptor.
export proc destroy_vcpu(vcpu: Vcpu) -> Result[Unit, Error] {
  var cleanup: List[Error] = []
  match darwin.hv_vcpu_destroy(vcpu.handle) {
    Ok(_) => {}
    Err(problem) => { cleanup += [translate("hv_vcpu_destroy", problem)] }
  }
  if let Err(problem) = unix.close_fd(vcpu.exited) { cleanup += [problem] }
  if cleanup.is_empty() { return Ok(()) }
  if cleanup.len() == 1 { return Err(cleanup[0]) }
  Err(errors.VmmError.Host(errors.combined(cleanup[0], cleanup[1..])), cause: cleanup[0])
}

## Lets a vCPU run until its next exit. Non-blocking: the exit is reported by
## the vCPU's descriptor and taken with take_exit.
export proc resume(vcpu: Vcpu) -> Result[Unit, Error] {
  match darwin.hv_resume(vcpu.handle) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_resume", problem))
  }
}

## Stops every running vCPU of the VM; each leaves with Canceled.
export proc stop(vm: Vm) -> Result[Unit, Error] {
  match darwin.hv_stop(vm.handle) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_stop", problem))
  }
}

## Takes the exit of a vCPU that has one.
export proc take_exit(vcpu: Vcpu) -> Result[Exit, Error] {
  match darwin.hv_take_exit(vcpu.handle) {
    Ok(.Canceled) => Ok(Canceled)
    Ok(.Exception({syndrome, virtual_address, physical_address})) => Ok(Exception(Fault(syndrome:, virtual_address:, physical_address:)))
    Ok(.VtimerActivated) => Ok(VtimerActivated)
    Ok(.Unknown) => Ok(Unknown)
    Ok(_) => Err(errors.VmmError.Host("hv_take_exit: unknown exit"))
    Err(problem) => Err(translate("hv_take_exit", problem))
  }
}

## Reads a general register.
export proc get_reg(vcpu: Vcpu, register: darwin.HvReg) -> Result[Int, Error] {
  match darwin.hv_get_reg(vcpu.handle, register) {
    Ok(value) => Ok(value)
    Err(problem) => Err(translate("hv_get_reg", problem))
  }
}

## Writes a general register.
export proc set_reg(vcpu: Vcpu, register: darwin.HvReg, value: Int) -> Result[Unit, Error] {
  match darwin.hv_set_reg(vcpu.handle, register, value) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_set_reg", problem))
  }
}

## Reads a system register.
export proc get_sys(vcpu: Vcpu, register: darwin.HvSysReg) -> Result[Int, Error] {
  match darwin.hv_get_sys_reg(vcpu.handle, register) {
    Ok(value) => Ok(value)
    Err(problem) => Err(translate("hv_get_sys_reg", problem))
  }
}

## Writes a system register.
export proc set_sys(vcpu: Vcpu, register: darwin.HvSysReg, value: Int) -> Result[Unit, Error] {
  match darwin.hv_set_sys_reg(vcpu.handle, register, value) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_set_sys_reg", problem))
  }
}

## Clears the virtual timer mask so a raised timer interrupt can be delivered.
export proc allow_vtimer(vcpu: Vcpu) -> Result[Unit, Error] {
  match darwin.hv_set_vtimer_mask(vcpu.handle, false) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_set_vtimer_mask", problem))
  }
}

## Raises or lowers an SPI line of the GIC.
export proc set_spi(vm: Vm, intid: Int, level: Bool) -> Result[Unit, Error] {
  match darwin.hv_set_spi(vm.handle, intid, level) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_set_spi", problem))
  }
}

## Releases the VM's GIC claim; the device itself ends with the VM.
export proc destroy_gic(vm: Vm) -> Result[Unit, Error] {
  match darwin.hv_gic_destroy(vm.handle) {
    Ok(_) => Ok(())
    Err(problem) => Err(translate("hv_gic_destroy", problem))
  }
}
