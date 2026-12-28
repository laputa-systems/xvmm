##! review.xsh -- STORE BASE HEAD CONTROLLER

use lib.approval

exit 2 unless args.len() == 4
let home = process.script_path()?.resolve()?.parent()
let target = approval.Target(base: args[1], head: args[2], controller: args[3])
let store = fp"{args[0]}"
let approved = approval.verify(home / "reviewers", store, target)?
proc check_signers() {
  let pinned = run.text git -C $store show f"{target.controller}:reviewers"
  fail "reviewers differ from the evaluator" unless pinned == (home / "reviewers").read_text()?
}
check_signers()
print (json.encode({...approved.target, approved: true, reviewer: approved.reviewer, evidence: approved.evidence})?)
