##! The device tree of the AArch64 board, following the nodes Firecracker writes
##! for arm64: linux,dummy-virt root, cpus, memory@ram past system memory, chosen,
##! a GICv3 intc, the armv8 timer, a fixed 24 MHz clock, psci 0.2 over hvc, the
##! ns16550a serial port and the PL031 RTC.

use boot.arm64.dtb
use boot.arm64.layout
use contracts.errors

const GIC_PHANDLE = 1
const CLOCK_PHANDLE = 2
const SPI_TYPE = 0
const PPI_TYPE = 1
const EDGE_RISING = 1
const LEVEL_HIGH = 4

pure invalid(reason: Str) -> Error { errors.VmmError.Invalid(f"board: {reason}") }

# Node name and compatible pairs.
pure hex(value: Int) -> Str {
  let digits = "0123456789abcdef"
  var out = ""
  var rest = value
  while rest > 0 {
    let at = rest % 16
    out = f"{digits[at..at + 1]}{out}"
    rest = rest / 16
  }
  if out == "" { "0" } else { out }
}

proc cpu_nodes(count: Int) -> Result[List[dtb.Item], Error] {
  return Err(invalid(f"processor count {count}")) if count < 1 or count > layout.MAX_VCPUS
  var items = [
    dtb.Open("cpus"),
    dtb.Field({name: "#address-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "#size-cells", value: dtb.cells([0])?}),
  ]
  for index in range(count) {
    items += [
      dtb.Open(f"cpu@{index}"),
      dtb.Field({name: "device_type", value: dtb.text("cpu")?}),
      dtb.Field({name: "compatible", value: dtb.text("arm,arm-v8")?}),
      dtb.Field({name: "enable-method", value: dtb.text("psci")?}),
      dtb.Field({name: "reg", value: dtb.cells([0, index])?}),
      dtb.Close,
    ]
  }
  items += [dtb.Close]
  items
}

pure interrupt_cells(kind: Int, number: Int, flags: Int) -> List[Int] { [kind, number, flags, kind, number, flags, kind, number, flags, kind, number, flags] }

proc gic_node() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("intc"),
    dtb.Field({name: "compatible", value: dtb.text("arm,gic-v3")?}),
    dtb.Field({name: "interrupt-controller", value: b""}),
    dtb.Field({name: "#interrupt-cells", value: dtb.cells([3])?}),
    dtb.Field({name: "reg", value: dtb.cells([0, layout.GIC_DIST, 0, layout.GIC_DIST_SIZE, 0, layout.redist_address(), 0, layout.GIC_REDIST_REGION])?}),
    dtb.Field({name: "phandle", value: dtb.cells([GIC_PHANDLE])?}),
    dtb.Field({name: "#address-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "#size-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "ranges", value: b""}),
    dtb.Field({name: "interrupts", value: dtb.cells([PPI_TYPE, 9, LEVEL_HIGH])?}),
    dtb.Close,
  ])
}

pure timer_node() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("timer"),
    dtb.Field({name: "compatible", value: dtb.text("arm,armv8-timer")?}),
    dtb.Field({name: "always-on", value: b""}),
    dtb.Field({name: "interrupts", value: dtb.cells([PPI_TYPE, 13, LEVEL_HIGH, PPI_TYPE, 14, LEVEL_HIGH, PPI_TYPE, 11, LEVEL_HIGH, PPI_TYPE, 10, LEVEL_HIGH])?}),
    dtb.Close,
  ])
}

pure clock_node() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("apb-pclk"),
    dtb.Field({name: "compatible", value: dtb.text("fixed-clock")?}),
    dtb.Field({name: "#clock-cells", value: dtb.cells([0])?}),
    dtb.Field({name: "clock-frequency", value: dtb.cells([layout.TIMEBASE])?}),
    dtb.Field({name: "clock-output-names", value: dtb.text("clk24mhz")?}),
    dtb.Field({name: "phandle", value: dtb.cells([CLOCK_PHANDLE])?}),
    dtb.Close,
  ])
}

pure psci_node() -> Result[List[dtb.Item], Error] {
  Ok([
    dtb.Open("psci"),
    dtb.Field({name: "compatible", value: dtb.text("arm,psci-0.2")?}),
    dtb.Field({name: "method", value: dtb.text("hvc")?}),
    dtb.Close,
  ])
}

pure device_node(name: Str, compatible: List[Str], address: Int, gsi: Int?, clocked: Bool) -> Result[List[dtb.Item], Error] {
  var items = [
    dtb.Open(name),
    dtb.Field({name: "compatible", value: dtb.texts(compatible)?}),
    dtb.Field({name: "reg", value: dtb.cells([0, address, 0, layout.DEVICE_SIZE])?}),
  ]
  if clocked {
    items += [
      dtb.Field({name: "clocks", value: dtb.cells([CLOCK_PHANDLE])?}),
      dtb.Field({name: "clock-names", value: dtb.text("apb_pclk")?}),
    ]
  }
  if let line = gsi {
    items += [dtb.Field({name: "interrupts", value: dtb.cells([SPI_TYPE, line, EDGE_RISING])?})]
  }
  items += [dtb.Close]
  items
}

# One virtio-mmio transport window.
proc virtio_node(index: Int) -> Result[List[dtb.Item], Error] {
  let address = layout.virtio_address(index)
  Ok([
    dtb.Open(f"virtio_mmio@{hex(address)}"),
    dtb.Field({name: "compatible", value: dtb.text("virtio,mmio")?}),
    dtb.Field({name: "reg", value: dtb.cells([0, address, 0, layout.VIRTIO_SIZE])?}),
    dtb.Field({name: "interrupts", value: dtb.cells([SPI_TYPE, layout.VIRTIO_GSI + index, LEVEL_HIGH])?}),
    dtb.Field({name: "dma-coherent", value: b""}),
    dtb.Close,
  ])
}

## The board's device tree: cpus processors, memory bytes of RAM, the kernel
## command line, the initrd window in chosen when initrd_size is above zero and
## devices virtio-mmio transports.
export proc encode(cpus: Int, memory: Int, command: Str, initrd_start: Int = 0, initrd_size: Int = 0, devices: Int = 0) -> Result[Bytes, Error] {
  return Err(invalid(f"memory {memory}")) if memory <= layout.SYSTEM_MEM + layout.FDT_SIZE or memory > layout.RAM_LIMIT
  return Err(invalid(f"virtio devices {devices}")) if devices < 0 or devices > layout.VIRTIO_DEVICES
  var items: List[dtb.Item] = [
    dtb.Open(""),
    dtb.Field({name: "compatible", value: dtb.text("linux,dummy-virt")?}),
    dtb.Field({name: "#address-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "#size-cells", value: dtb.cells([2])?}),
    dtb.Field({name: "interrupt-parent", value: dtb.cells([GIC_PHANDLE])?}),
  ]
  for part in [cpu_nodes(cpus)?, [
    dtb.Open("memory@ram"),
    dtb.Field({name: "device_type", value: dtb.text("memory")?}),
    dtb.Field({name: "reg", value: dtb.cells([0, layout.RAM_BASE + layout.SYSTEM_MEM, 0, memory - layout.SYSTEM_MEM])?}),
    dtb.Close,
    dtb.Open("chosen"),
    dtb.Field({name: "bootargs", value: dtb.text(command)?}),
  ]] { for item in part { items += [item] } }
  if initrd_size > 0 {
    let low = initrd_start % 4294967296
    let high = initrd_start / 4294967296
    let end = initrd_start + initrd_size
    let end_low = end % 4294967296
    let end_high = end / 4294967296
    items += [dtb.Field({name: "linux,initrd-start", value: dtb.cells([high, low])?})]
    items += [dtb.Field({name: "linux,initrd-end", value: dtb.cells([end_high, end_low])?})]
  }
  items += [dtb.Close]
  for part in [gic_node()?, timer_node()?, clock_node()?, psci_node()?,
               device_node(f"uart@{hex(layout.UART)}", ["ns16550a"], layout.UART, layout.SERIAL_GSI, true)?,
               device_node(f"rtc@{hex(layout.RTC)}", ["arm,pl031", "arm,primecell"], layout.RTC, null, true)?] {
    for item in part { items += [item] }
  }
  for index in range(devices) {
    for item in virtio_node(index)? { items += [item] }
  }
  items += [dtb.Close]
  dtb.encode(items, 0, [])
}
