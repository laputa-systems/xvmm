##! Operations and constants of the AArch64 probe guest (guest/probe-arm64.S).
##!
##! Its operations share the record format of the x86 probe: the builders in
##! probe.xsh apply. The AArch64 ones start at code 64.

use probe

## Where the probe's RAM begins.
export const BASE = 1073741824
## Where the monitor loads the probe image in its RAM.
export const LOAD = 1073741824 + 2097152
## Scratch memory in the probe's RAM: 16 MiB in, clear of the image at 2 MiB.
export const SCRATCH = BASE + 16777216
## The PL011 serial port.
export const UART = 150994944
## The PSCI function identifier that reports the PSCI version.
export const PSCI_VERSION = 2214592512
## The PSCI function identifier that turns the machine off.
export const PSCI_SYSTEM_OFF = 2214592520

## System registers the probe reads and writes (see probe-arm64.S sysread).
export const MPIDR = 0
## The MIDR_EL1 register index for the probe.
export const MIDR = 1
## The CNTFRQ_EL0 register index for the probe.
export const CNTFRQ = 2
## The CNTVCT_EL0 register index for the probe.
export const CNTVCT = 3
## The TPIDR_EL1 register index for the probe.
export const TPIDR = 4
## The CurrentEL register index for the probe.
export const CURRENT_EL = 5
## The DAIF register index for the probe.
export const DAIF = 6
## The SCTLR_EL1 register index for the probe.
export const SCTLR = 7
## The CNTV_CTL_EL0 register index for the probe.
export const CNTV_CTL = 8
## The CNTV_CVAL_EL0 register index for the probe.
export const CNTV_CVAL = 9

## Calls PSCI through HVC #0 and reports x0.
export pure psci(function: Int, arg0 = 0, arg1 = 0) -> probe.Op {
  probe.Op(code: 64, a: function, b: arg0, c: arg1)
}

## Reads one system register.
export pure sysread(index: Int) -> probe.Op { probe.Op(code: 65, a: index) }

## Writes one system register.
export pure syswrite(index: Int, value: Int) -> probe.Op { probe.Op(code: 66, a: index, b: value) }

## Waits for one byte from the PL011, or reports timeout after ms.
export pure uart_read(ms = 2000) -> probe.Op { probe.Op(code: 67, a: ms) }

## Stores the virtual counter at address.
export pure counter(address: Int) -> probe.Op { probe.Op(code: 68, a: address) }
