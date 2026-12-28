use lib.approval

tempdir store {
  let key = store / "key"
  let signers = store / "reviewers"
  run ssh-keygen -q -t ed25519 -N "" -f $key
  signers.write(f"xvmm-coordinator namespaces=\"xvmm-review\" {(store / "key.pub").read_text()?}")
  let target = approval.Target(base: "a".repeat(40)?, head: "b".repeat(40)?, controller: "c".repeat(40)?)
  let header = f"{target.base} {target.head} {target.controller}\n"
  let report = f"{header}Checked the changed callers."
  assert approval.verify(signers, store, target) is Err(_)
  assert approval.sign(key, store, target, "writer", "writer", report) is Err(_)
  assert approval.sign(key, store, target, "writer", "coordinator", report) is Err(_)
  assert approval.sign(key, store, target, "writer", "scout", "placeholder") is Err(_)
  assert approval.sign(key, store, target, "writer", "scout", header) is Err(_)
  let short = approval.Target(base: "a b", head: "c", controller: "d")
  assert approval.sign(key, store, short, "writer", "scout", "a b c d\nChecked") is Err(_)
  approval.sign(key, store, target, "writer", "scout", report)
  let accepted = approval.verify(signers, store, target)?
  assert accepted.reviewer == "scout" and accepted.evidence == hash.sha256(bytes.from_text(report)).hex()
  let other = "d".repeat(40)?
  for changed in [{...target, base: other}, {...target, head: other}, {...target, controller: other}] {
    assert approval.sign(key, store, changed, "writer", "scout", report) is Err(_)
    assert approval.verify(signers, store, changed) is Err(_)
  }
  let files = fs.children(store / "reviews/v2")? |> collect
  assert files.len() == 1
  let file = files[0].path
  let saved = file.read_text()?
  file.write(saved.replace("callers", with: "tests"))
  assert approval.verify(signers, store, target) is Err(_)
  file.write(saved.replace("scout", with: "other"))
  assert approval.verify(signers, store, target) is Err(_)
  file.write("{}")
  assert approval.verify(signers, store, target) is Err(_)
}
print "independent review controls passed"
