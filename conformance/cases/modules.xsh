##! Cases that need no virtual machine: a script of units/ calls the modules of
##! a candidate. Firecracker has no such modules, so contract.json holds what
##! they must print.

use guest
use unit

## Plays a case.
export proc play(family: Str, name: Str, kit: guest.Kit) -> Result[Str, Error] {
  let script = match family {
    "ABI" => "layout"
    "RAM" => "ram"
    "VQ" => "ring"
    "CFG" => "config"
    "API" => "api"
    "SEC" => "filter"
    "SNAP" => "format"
    "BLK" => "block"
    "NET" => "nic"
    else => { fail f"no family U:{family}" }
  }
  Ok(unit.evaluate(kit, script, words: [name])?.trim())
}
