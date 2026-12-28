##! The coordinator attests to the author, reviewer and report for one exact target.

const SIGNER = "xvmm-coordinator"
const NAMESPACE = "xvmm-review"

## The three commits the reviewer inspected.
export type Target = {base: Str, head: Str, controller: Str}

## The signed statement. evidence is the digest of the complete review file.
export type Approval = {target: Target, author: Str, reviewer: Str, evidence: Str}

type Signed = {statement: Str, signature: Str, report: Str}

pure place(store: Path, target: Target) -> Result[Path] {
  for commit in [target.base, target.head, target.controller] {
    fail f"expected a full commit ID, got {commit}" unless rx"^[0-9a-f]{40}$".matches(commit)
  }
  let identity = hash.sha256(bytes.from_text(f"{target.base} {target.head} {target.controller}")).hex()
  Ok(store / "reviews" / "v2" / f"{identity}.json")
}

pure validate(record: Approval, text: Str) -> Result[Unit] {
  let {author, reviewer, target, evidence} = record
  fail "identify the author" if author.trim().is_empty() or author != author.trim()
  fail "an independent reviewer is required" if reviewer.trim().is_empty() or reviewer != reviewer.trim() or reviewer in [author, SIGNER, "coordinator"]
  let header = f"{target.base} {target.head} {target.controller}\n"
  fail "the review must name this base, head and evaluator" unless text.starts_with(header)
  fail "the report is empty" if text.trim() == header.trim()
  fail "the review text has changed" unless hash.sha256(bytes.from_text(text)).hex() == evidence
  Ok(())
}

## Records an approval, signed with the private key of the coordinator.
export proc sign(key: Path, store: Path, target: Target, author: Str, reviewer: Str, text: Str) -> Result[Unit, Error] {
  let record = Approval(target:, author:, reviewer:, evidence: hash.sha256(bytes.from_text(text)).hex())
  validate(record, text)
  let file = place(store, target)?
  file.parent().mkdir(parents: true)
  let statement = json.encode(record)?
  tempdir temp {
    let input = temp / "statement"
    input.write(statement)
    run ssh-keygen -q -Y sign -f $key -n $NAMESPACE $input
    let signed = Signed(statement:, signature: (temp / "statement.sig").read_text()?, report: text)
    file.write_atomic(json.encode(signed)?)
  }
}

## Reads the approval of a change and checks its signature and its review.
export proc verify(signers: Path, store: Path, target: Target) -> Result[Approval, Error] {
  let file = place(store, target)?
  fail "nobody approved this change" unless file.exists()?
  let signed = json.read(file)?.require_exact(Signed)?
  tempdir temp {
    let signature = temp / "statement.sig"
    signature.write(signed.signature)
    let checked = process.run(process.command_argv(
      "ssh-keygen", ["ssh-keygen", "-q", "-Y", "verify", "-f", signers.display(), "-I", SIGNER, "-n", NAMESPACE, "-s", signature.display()],
      stdin: bytes.from_text(signed.statement), stdout: p"/dev/null", accept: range(256) |> collect,
    ))?
    fail "the approval is not signed by the coordinator" unless checked.ok
  }
  let record = json.decode(signed.statement)?.require_exact(Approval)?
  fail "the approval is for another change" unless record.target == target
  validate(record, signed.report)
  Ok(record)
}
