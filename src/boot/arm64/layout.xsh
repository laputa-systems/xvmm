##! Guest-physical addresses of the AArch64 board.

use contracts.errors
use memory.guest

## Where RAM begins: 0x40000000.
export const RAM_BASE = 1073741824
## The largest RAM size this board places: 1 GiB.
export const RAM_LIMIT = 1073741824

## Where the kernel Image is loaded: the first 2 MiB-aligned address in RAM.
export const KERNEL_LOAD = 1073741824 + 2097152
## The kernel image and its data may not reach past this offset in RAM: 128 MiB.
export const KERNEL_LIMIT = 134217728

## The PL011 serial port.
export const UART = 150994944
## The PL011's size.
export const UART_SIZE = 4096

## The GIC distributor's size (64 KiB).
export const GIC_DISTRIBUTOR_SIZE = 65536
## The GIC redistributor's size per processor (128 KiB).
export const GIC_REDISTRIBUTOR_SIZE = 131072
## The GIC redistributor region's size (32 MiB).
export const GIC_REDISTRIBUTOR_REGION = 33554432
## The first SPI line.
export const GIC_SPI_BASE = 32
## How many SPI lines there are.
export const GIC_SPI_COUNT = 988

## The maximum number of processors a machine may have on this board.
export const MAX_VCPUS = 64

## The timer's timebase: 24 MHz on Apple Silicon.
export const TIMEBASE = 24000000

## Guest RAM ranges for a size: one range from RAM_BASE.
export pure ranges(size: Int) -> List[guest.Range] {
  [guest.Range(start: RAM_BASE, length: size, offset: 0)]
}

## Allocates zeroed RAM below dir at the arm64 memory map.
export proc memory(dir: Path, size: Int) -> Result[guest.Memory, Error] {
  return Err(errors.VmmError.Invalid(f"RAM size {size} exceeds {RAM_LIMIT}")) if size <= 0 or size > RAM_LIMIT
  guest.allocate_ranges(dir, size, ranges(size))
}
