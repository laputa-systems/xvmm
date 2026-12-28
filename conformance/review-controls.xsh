use lib.approval

tempdir store {
  let key = store / "key"
  let signers = store / "reviewers"
  run ssh-keygen -q -t ed25519 -N "" -f $key
  signers.write(f"xvmm-coordinator namespaces=\"xvmm-review\" {(store / "key.pub").read_text()?}")
  let target = approval.Target(base: "a", head: "b", controller: "c")
  let report = "a b c\nChecked the changed callers."
  assert approval.verify(signers, store, target) is Err(_)
  assert approval.sign(key, store, target, "writer", "writer", report) is Err(_)
  assert approval.sign(key, store, target, "writer", "coordinator", report) is Err(_)
  assert approval.sign(key, store, target, "writer", "scout", "placeholder") is Err(_)
  assert approval.sign(key, store, target, "writer", "scout", "a b c\n  ") is Err(_)
  approval.sign(key, store, target, "writer", "scout", report)
  let accepted = approval.verify(signers, store, target)?
  assert accepted.reviewer == "scout" and accepted.evidence == hash.sha256(bytes.from_text(report)).hex()
  for changed in [{...target, base: "d"}, {...target, head: "d"}, {...target, controller: "d"}] {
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
