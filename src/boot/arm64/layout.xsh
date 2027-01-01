##! Guest-physical addresses of the AArch64 board, which mirrors the arm64
##! microVM Firecracker describes: RAM at 2 GiB, an ns16550a serial and a PL031
##! RTC in the 32-bit device window, and a GICv3 below that window.

use contracts.errors
use memory.guest

## Where RAM begins: 0x80000000.
export const RAM_BASE = 2147483648
## The largest RAM size this board places: 1 GiB.
export const RAM_LIMIT = 1073741824
## The first 2 MiB of RAM is system memory: boot structures and the device tree.
export const SYSTEM_MEM = 2097152
## Where the kernel Image is loaded: the start of RAM past system memory.
export const KERNEL_LOAD = 2149580800
## The device tree blob occupies the last 2 MiB of RAM.
export const FDT_SIZE = 2097152
## How far from RAM_BASE the kernel and its data may reach: up to the FDT area.
export const KERNEL_END = 1071644672

## The 32-bit device window begins here: 0x40000000.
export const DEVICES = 1073741824
## The PL031 RTC in the device window: 0x40001000.
export const RTC = 1073745920
## The ns16550a serial port in the device window: 0x40002000.
export const UART = 1073750016
## One device frame.
export const DEVICE_SIZE = 4096

## The GICv3 distributor at the top of the window below the devices: 0x3fff0000.
export const GIC_DIST = 1073676288
## The distributor's size: 64 KiB.
export const GIC_DIST_SIZE = 65536
## One processor's GICv3 redistributor frame: 128 KiB.
export const GIC_REDIST_SIZE = 131072
## The redistributor region of the framework's GIC, 32 MiB, ending at the
## distributor: 0x3dff0000.
export const GIC_REDIST_REGION = 33554432
## Where the redistributor region begins.
export const GIC_REDIST = 1040121856

## The virtio-mmio device window: the first 4 KiB frame at 0xc0001000, the same
## address the x86 layout uses, so the conformance guests reach both the same.
export const VIRTIO = 3221229568
## The size of one virtio-mmio frame.
export const VIRTIO_SIZE = 4096
## The most virtio devices the board places.
export const VIRTIO_DEVICES = 8
## The first SPI number.
export const SPI_BASE = 32
## How many SPI lines the board reports.
export const SPI_COUNT = 96
## The interrupt line of the serial port, as a GSI from zero.
export const SERIAL_GSI = 1
## The first GIC SPI line of the virtio devices, after the serial port and the RTC.
export const VIRTIO_GSI = 2
## The interrupt line of the RTC.
export const RTC_GSI = 0

## The maximum number of processors a machine may have on this board.
export const MAX_VCPUS = 64
## The timer's timebase: 24 MHz.
export const TIMEBASE = 24000000

## Guest RAM ranges for a size: one range from RAM_BASE.
export pure ranges(size: Int) -> List[guest.Range] {
  [guest.Range(start: RAM_BASE, length: size, offset: 0)]
}

## Where a device tree of this RAM size goes: the last 2 MiB of RAM.
export pure fdt_address(size: Int) -> Int { RAM_BASE + size - FDT_SIZE }

## Where the redistributor region begins, below the distributor.
export pure redist_address() -> Int { GIC_REDIST }

## Where the frame of a virtio device is.
export pure virtio_address(device: Int) -> Int { VIRTIO + device * VIRTIO_SIZE }

## The GIC interrupt id of a virtio device.
export pure virtio_intid(device: Int) -> Int { SPI_BASE + VIRTIO_GSI + device }

## Allocates zeroed RAM below dir at the arm64 memory map.
export proc memory(dir: Path, size: Int) -> Result[guest.Memory, Error] {
  return Err(errors.VmmError.Invalid(f"RAM size {size} exceeds {RAM_LIMIT}")) if size <= 0 or size > RAM_LIMIT
  guest.allocate_ranges(dir, size, ranges(size))
}
