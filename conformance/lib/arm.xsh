##! Operations and constants of the AArch64 probe guest (guest/probe-arm64.S).
##!
##! Its operations share the record format of the x86 probe: the builders in
##! probe.xsh apply. The AArch64 ones start at code 64.

use probe

## Where the probe's RAM begins: 0x80000000.
export const BASE = 2147483648
## Where the monitor loads the probe image in its RAM: 0x80200000.
export const LOAD = 2149580800
## Scratch memory in the probe's RAM: 16 MiB in, clear of the image at 2 MiB.
export const SCRATCH = BASE + 16777216
## The board's ns16550a serial port: 0x40002000.
export const UART = 1073750016
## The PL011 serial port's base on a QEMU virt witness machine, 0x09000000.
export const PL011 = 150994944
## The script word's PL011 flag above the serial base.
export const PL011_FLAG = 4294967296
## The PSCI function identifier that reports the PSCI version: PSCI 1.1, 0x10001,
## on both Linux KVM and the macOS reference.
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
## The ID_AA64MMFR4_EL1 register index for the probe: its low field NV reports
## nested virtualization support (FEAT_NV/FEAT_NV2), which no guest sees here.
export const MMFR4 = 10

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

## The interrupt id of the EL1 virtual timer, a PPI: 27.
export const TIMER_INTID = 27

## Starts processor id with PSCI CPU_ON and reports ok or timeout: the second
## processor runs its entry, reports ready and waits.
export pure start_cpu(id: Int) -> probe.Op { probe.Op(code: 24, a: id) }

## Makes the started processor id add one to the word at address count times,
## reports absent when the processor was not started.
export pure run_cpu(id: Int, address: Int, count: Int) -> probe.Op { probe.Op(code: 25, a: id, b: address, c: count) }

## Arms the EL1 virtual timer for ticks of the 24 MHz counter after now;
## periodic repeats, and zero stops it.
export pure timer(ticks: Int, periodic: Bool = false) -> probe.Op {
  probe.Op(code: 23, a: ticks, b: TIMER_INTID, c: if periodic { 1 } else { 0 })
}

## Reports how many interrupts of intid were delivered to the guest.
export pure irq_count(intid = TIMER_INTID) -> probe.Op { probe.Op(code: 11, a: intid) }

## Waits until intid was delivered count times; reports ok or timeout after ms.
export pure irq_wait(count = 1, intid = TIMER_INTID, ms = 2000) -> probe.Op { probe.Op(code: 12, a: intid, b: count, c: ms) }

## Forgets the deliveries of intid.
export pure irq_clear(intid = TIMER_INTID) -> probe.Op { probe.Op(code: 35, a: intid) }

## The serial port word the probe reads from the script header: the base and,
## with pl011 set, the flag that selects the PL011 register layout.
export pure serial(base: Int, pl011: Bool = false) -> Int { base + (if pl011 { PL011_FLAG } else { 0 }) }
