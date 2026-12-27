##! Finds the scenario of a case ID.

use cases.abi
use cases.api
use cases.blk
use cases.boot_x86
use cases.cfg
use cases.irq
use cases.network
use cases.pci
use cases.ram
use cases.sec
use cases.snap
use cases.vq
use cases.vsock
use guest

## Plays the scenario of a case and returns its transcript.
export proc play(id: Str, kit: guest.Kit) -> Result[Str, Error] {
  let family = id.split("/")[0]
  let name = id.split("/")[1]
  match family {
    "ABI" => abi.play(name, kit)
    "API" => api.play(name, kit)
    "BLK" => blk.play(name, kit)
    "BOOT-X86" => boot_x86.play(name, kit)
    "CFG" => cfg.play(name, kit)
    "IRQ" => irq.play(name, kit)
    "NET" => network.play(name, kit)
    "PCI" => pci.play(name, kit)
    "RAM" => ram.play(name, kit)
    "SEC" => sec.play(name, kit)
    "SNAP" => snap.play(name, kit)
    "VQ" => vq.play(name, kit)
    "VSOCK" => vsock.play(name, kit)
    else => fail f"no family {family}"
  }
}
