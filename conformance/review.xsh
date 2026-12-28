##! The approval the campaign controller asks for: review.xsh -- STORE BASE HEAD
##! CONTROLLER. The coordinator signs an approval with sign.xsh after a reviewer
##! read the change. It names the change by its content, so it survives a move to
##! another base and nothing else.

use lib.approval

exit 2 unless args.len() == 4
let store = fp"{args[0]}"
let home = process.script_path()?.resolve()?.parent()
let approved = approval.verify(home / "reviewers", store, approval.change(store, args[1], args[2])?)?

proc require_controller() { fail "the approval is for another evaluator" unless approved.controller == args[3] }

require_controller()
print (json.encode({base: args[1], head: args[2], controller: args[3], approved: true, reviewer: approved.reviewer, evidence: approved.evidence})?)
