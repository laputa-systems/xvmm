use score

exit 2 unless args.len() == 4
let before = fp"{args[0]}"
let base = args[1]
let after = fp"{args[2]}"
let head = args[3]
let delta = score.compare(before, base, after, head)?
proc check() {
  fail "the landing gained no cases" if delta.gained.is_empty()
  if let Ok(_) = score.compare(after, head, before, base) { fail "the controller accepted a regression" }
}
check()
print f"gain {base}..{head}: {delta.gained.join(" ")}"
