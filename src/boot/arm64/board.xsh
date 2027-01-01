##! The device tree of the AArch64 board: processors, the PSCI conduit, the GIC,
##! the architected timer, the PL011 and the chosen boot arguments.

use boot.arm64.dtb
use boot.arm64.layout
use contracts.errors

const COMPATIBLE = "xvmm,virt"
const PSCI_CONDUIT = "hvc"
# PSCI 1.1 (the QEMU virt value the probe reports).
const PSCI_VERSION = 65537
const SPI_FLAG = 4
const PPI_FLAG = 4
# GICv3 distributor and redistributor sizes in the tree.
const GIC_DIST = 65536
const GIC_REDIST = 33554432
# The phandle of the interrupt controller in the tree.
const GIC_PHANDLE = 1

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"board: {reason}") }

# The cpus node: one cpu per processor, all enabled by PSCI.
proc cpu_nodes(count: Int) -> Result[List[dtb.Item], Error] {
  return Err(invalid(f"processor count {count}")) if count < 1 or count > layout.MAX_VCPUS
  var items = [
    dtb.Open("cpus"),
    dtb.Field({name: "#address-cells", value: dtb.cells([1])?}),
    dtb.Field({name: "#size-cells", value: dtb.cells([0])?}),
    dtb.Field({name: "timebase-frequency", value: dtb.cells([layout.TIMEBASE])?}),
  ]
  for index in range(count) {
    items += [
      dtb.Open(f"cpu@{index}"),
      dtb.Field({name: "device_type", value: dtb.text("cpu")?}),
      dtb.Field({name: "reg", value: dtb.cells([index])?}),
      dtb.Field({name: "compatible", value: dtb.text("arm,armv8")?}),
      dtb.Field({name: "enable-method", value: dtb.text("psci")?}),
      dtb.Close,
    ]
  }
  items += [dtb.Close]
  items
}

# The armv8 timer: four PPIs, level high.
pure timer() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("timer"),
    dtb.Field({name: "compatible", value: dtb.text("arm,armv8-timer")?}),
    dtb.Field({name: "always-on", value: b""}),
    dtb.Field({name: "interrupts", value: dtb.cells([1, 13, PPI_FLAG, 1, 14, PPI_FLAG, 1, 11, PPI_FLAG, 1, 10, PPI_FLAG])?}),
    dtb.Close,
  ])
}

# The GICv3 distributor and its redistributor region.
pure gic() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("interrupt-controller@8000000"),
    dtb.Field({name: "compatible", value: dtb.text("arm,gic-v3")?}),
    dtb.Field({name: "#interrupt-cells", value: dtb.cells([3])?}),
    dtb.Field({name: "interrupt-controller", value: b""}),
    dtb.Field({name: "phandle", value: dtb.cells([GIC_PHANDLE])?}),
    dtb.Field({name: "reg", value: dtb.cells([0, 134217728, 0, GIC_DIST, 0, 134873088, 0, GIC_REDIST])?}),
    dtb.Close,
  ])
}

# The PL011 on SPI 1.
pure uart() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("pl011@9000000"),
    dtb.Field({name: "compatible", value: dtb.text("arm,pl011")?}),
    dtb.Field({name: "reg", value: dtb.cells([0, layout.UART, 0, layout.UART_SIZE])?}),
    dtb.Field({name: "interrupts", value: dtb.cells([0, 1, SPI_FLAG])?}),
    dtb.Close,
  ])
}

pure psci() -> List[dtb.Item] {
  [
    dtb.Open("psci"),
    dtb.Field({name: "compatible", value: dtb.text("arm,psci-1.0")?}),
    dtb.Field({name: "method", value: dtb.text(PSCI_CONDUIT)?}),
    dtb.Close,
  ]
}

## The board's device tree: cpus processors, memory bytes of RAM at RAM_BASE and
## the kernel command line. root_address is the guest-physical address the tree
## is loaded at, which the reservation map protects.
export proc encode(cpus: Int, memory: Int, command: Str, root_address: Int = 0) -> Result[Bytes, Error] {
  return Err(invalid(f"memory {memory}")) if memory < 16777216 or memory > layout.RAM_LIMIT
  let root = [
    dtb.Open(""),
    dtb.Field({name: "#address-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "#size-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "compatible", value: dtb.texts([COMPATIBLE, "linux,dummy-virt"])?}),
    dtb.Field({name: "interrupt-parent", value: dtb.cells([GIC_PHANDLE])?}),
    dtb.Open("chosen"),
    dtb.Field({name: "bootargs", value: dtb.text(command)?}),
    dtb.Field({name: "stdout-path", value: dtb.text("/pl011@9000000")?}),
    dtb.Close,
    dtb.Open("memory@40000000"),
    dtb.Field({name: "device_type", value: dtb.text("memory")?}),
    dtb.Field({name: "reg", value: dtb.cells([0, layout.RAM_BASE, 0, memory])?}),
    dtb.Close,
  ]
  var items: List[dtb.Item] = root
  for part in [cpu_nodes(cpus)?, psci(), gic()?, timer()?, uart()?] { for item in part { items += [item] } }
  items += [dtb.Close]
  var reservations: List[dtb.Reservation] = []
  if root_address > 0 {
    let held = dtb.Reservation(address: root_address, size: 2097152)
    reservations += [held]
  }
  dtb.encode(items, 0, reservations)
}
