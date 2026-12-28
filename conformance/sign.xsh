##! sign.xsh -- KEY STORE BASE HEAD CONTROLLER AUTHOR REVIEWER FILE

use lib.approval

exit 2 unless args.len() == 8
let target = approval.Target(base: args[2], head: args[3], controller: args[4])
approval.sign(fp"{args[0]}", fp"{args[1]}", target, args[5], args[6], fp"{args[7]}".read_text()?)
