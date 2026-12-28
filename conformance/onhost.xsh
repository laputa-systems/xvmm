##! Runs another script of the evaluator on the KVM host: onhost.xsh SCRIPT
##! WORD..., for example fixtures.xsh, or freeze.xsh with the path of Firecracker
##! there. See case.xsh for the host.

use lib.host

exit 2 if args.is_empty()
let home = process.script_path()?.resolve()?.parent()
exit host.perform(home, home.parent(), args[0], args[1..])?.exit_code()?
