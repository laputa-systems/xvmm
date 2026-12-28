##! review.xsh -- STORE BASE HEAD CONTROLLER

use lib.approval

exit 2 unless args.len() == 4
let home = process.script_path()?.resolve()?.parent()
let target = approval.Target(base: args[1], head: args[2], controller: args[3])
let approved = approval.verify(home / "reviewers", fp"{args[0]}", target)?
print (json.encode({...approved.target, approved: true, reviewer: approved.reviewer, evidence: approved.evidence})?)
