##! Guest-physical addresses, I/O ports and interrupt lines of the x86-64 board.

## The end of the RAM below 4 GiB. More RAM continues at HIGH_MEMORY. 0xc0000000.
export const LOW_MEMORY_END = 3221225472
## High memory: 0x100000000.
export const HIGH_MEMORY = 4294967296

## The first MiB: usable RAM ends where the extended BIOS data area begins. 0x9fc00.
export const EBDA = 654336
## System end: 0xe0000.
export const SYSTEM_END = 917504
## Kernel min: 0x100000.
export const KERNEL_MIN = 1048576

## Boot gdt: 0x500.
export const BOOT_GDT = 1280
## Boot idt: 0x520.
export const BOOT_IDT = 1312
## Pvh start info: 0x6000.
export const PVH_START_INFO = 24576
## Pvh modules: 0x6040.
export const PVH_MODULES = 24640
## Pvh memory map: 0x7000.
export const PVH_MEMORY_MAP = 28672
## Zero page: 0x7000.
export const ZERO_PAGE = 28672
## Boot stack: 0x8ff0.
export const BOOT_STACK = 36848
## Page tables: 0x9000.
export const PAGE_TABLES = 36864
## Command line: 0x20000.
export const COMMAND_LINE = 131072
## Command line max.
export const COMMAND_LINE_MAX = 2048

## Device windows, each one page, from here up. 0xc0001000.
export const MMIO_DEVICES = 3221229568
## Mmio device size: 0x1000.
export const MMIO_DEVICE_SIZE = 4096
## Pci config: 0xeec00000.
export const PCI_CONFIG = 4005560320
## Pci config size: 0x10000000.
export const PCI_CONFIG_SIZE = 268435456
## Ioapic: 0xfec00000.
export const IOAPIC = 4273995776
## Local apic: 0xfee00000.
export const LOCAL_APIC = 4276092928
## Tss: 0xfffbd000.
export const TSS = 4294692864

## Serial port: 0x3f8.
export const SERIAL_PORT = 1016
## Serial line.
export const SERIAL_LINE = 4
## Keyboard port: 0x60.
export const KEYBOARD_PORT = 96
## ACPI sleep control register: 0x604 (one byte).
export const SLEEP_CONTROL_PORT = 1540
## ACPI sleep status register: 0x606 (one byte).
export const SLEEP_STATUS_PORT = 1542
## First device line.
export const FIRST_DEVICE_LINE = 5
## Last device line.
export const LAST_DEVICE_LINE = 23
