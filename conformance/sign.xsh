##! Approves a change: sign.xsh -- KEY STORE BASE HEAD CONTROLLER REVIEWER FILE.
##! FILE is the text of the review. Only the coordinator holds KEY; the public
##! half is in the file reviewers.

use lib.approval

exit 2 unless args.len() == 7
let store = fp"{args[1]}"
let text = fp"{args[6]}".read_text()?
exit 2 if text.trim().is_empty() or args[5].trim().is_empty()
approval.sign(fp"{args[0]}", store, approval.Approval(
  change: approval.change(store, args[2], args[3])?, controller: args[4], reviewer: args[5], evidence: hash.sha256(bytes.from_text(text)).hex(),
), text)
