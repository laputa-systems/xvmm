##! Signed approvals of changes. An approval lies in the integration store as
##! reviews/CHANGE.json with its signature and the text of the review next to it.

const SIGNER = "xvmm-coordinator"
const NAMESPACE = "xvmm-review"

## What was approved. change identifies the content, evidence is the digest of
## the review text and controller the commit of the evaluator.
export type Approval = {change: Str, controller: Str, reviewer: Str, evidence: Str}

## Identifies the files a range of commits changes and their content before and
## after, whatever else its base holds. Without a range it identifies the whole tree.
export proc change(store: Path, base: Str, head: Str) -> Result[Str, Error] {
  if base == head {
    let tree = run.text git -C $store rev-parse f"{head}^{{tree}}"
    return Ok(hash.sha256(bytes.from_text(tree)).hex())
  }
  let paths = run.text git -C $store diff-tree -r -z --raw --no-renames --no-abbrev $base $head
  fail "the change is empty" if paths.is_empty()
  Ok(hash.sha256(bytes.from_text(paths)).hex())
}

proc place(store: Path, change: Str, suffix: Str) -> Result[Path] {
  fail "not a change" unless rx"^[0-9a-f]{64}$".matches(change)
  Ok(store / "reviews" / f"{change}.{suffix}")
}

## Records an approval, signed with the private key of the coordinator.
export proc sign(key: Path, store: Path, approval: Approval, text: Str) -> Result[Unit, Error] {
  let statement = place(store, approval.change, "json")?
  statement.parent().mkdir()
  place(store, approval.change, "md")?.write(text)
  statement.write(json.encode(approval)?)
  let signature = place(store, approval.change, "json.sig")?
  signature.remove(missing_ok: true)
  run ssh-keygen -q -Y sign -f $key -n $NAMESPACE $statement
}

## Reads the approval of a change and checks its signature and its review.
export proc verify(signers: Path, store: Path, change: Str) -> Result[Approval, Error] {
  let statement = place(store, change, "json")?
  let signature = place(store, change, "json.sig")?
  fail "nobody approved this change" unless statement.exists()? and signature.exists()?
  let checked = process.run(process.command_argv(
    "ssh-keygen", ["ssh-keygen", "-q", "-Y", "verify", "-f", signers.display(), "-I", SIGNER, "-n", NAMESPACE, "-s", signature.display()],
    stdin: statement, stdout: p"/dev/null", accept: range(256) |> collect,
  ))?
  fail "the approval is not signed by the coordinator" unless checked.ok
  let approval = json.read(statement)?.require_exact(Approval)?
  fail "the approval is for another change" unless approval.change == change
  fail "the review text has changed" unless hash.sha256(place(store, change, "md")?)?.hex() == approval.evidence
  Ok(approval)
}
