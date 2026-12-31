##! Finds the scenario of a case ID.

use cases.abi
use cases.api
use cases.arm64
use cases.blk
use cases.boot_x86
use cases.cfg
use cases.consumer
use cases.irq
use cases.modules
use cases.network
use cases.pci
use cases.provenance
use cases.ram
use cases.sec
use cases.snap
use cases.vq
use cases.vsock
use guest

## Plays the scenario of a case and returns its transcript. The ID of a case for
## one platform has no profile; the others start with U:.
export proc play(id: Str, kit: guest.Kit) -> Result[Str, Error] {
  if id.starts_with("U:") { return modules.play(id[2..].split("/")[0], id.split("/")[1], kit) }
  if id.starts_with("M-ARM:") { return arm64.play(id[6..].split("/")[0], id.split("/")[1], kit) }
  let family = id.split("/")[0]
  let name = id.split("/")[1]
  match family {
    "ABI" => abi.play(name, kit)
    "API" => api.play(name, kit)
    "BLK" => blk.play(name, kit)
    "BOOT-X86" => boot_x86.play(name, kit)
    "CFG" => cfg.play(name, kit)
    "CONSUMER" => consumer.play(name, kit)
    "IRQ" => irq.play(name, kit)
    "NET" => network.play(name, kit)
    "PCI" => pci.play(name, kit)
    "PROVENANCE" => provenance.play(name, kit)
    "RAM" => ram.play(name, kit)
    "SEC" => sec.play(name, kit)
    "SNAP" => snap.play(name, kit)
    "VQ" => vq.play(name, kit)
    "VSOCK" => vsock.play(name, kit)
    else => fail f"no family {family}"
  }
}
