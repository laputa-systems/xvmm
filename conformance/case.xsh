##! Plays cases against the sources of this tree: case.xsh NAME... A name is a
##! case ID or a unit of conformance/plan.json, and may repeat. Runs on an x86 KVM host, or on the
##! one that XVMM_KVM_HOST names for ssh. Lines with - were expected, lines with +
##! observed.

use lib.host

exit 2 if args.is_empty()
let home = process.script_path()?.resolve()?.parent()
exit host.perform(home, home.parent(), "try.xsh", ["candidate", @args])?.exit_code()?
