##! What the evaluator holds fixed: the runtime, the guest files and the
##! transcript each case must have.

## One pinned runtime binary: its XSH commit and SHA-256.
export type Pin = {commit: Str, sha256: Str}

## The runtime that runs the evaluator and the candidate. commit is the source.
## commit and sha256 pin the Linux x86-64 host, which grades the L-X86 and U
## profiles; hosts pins the runtime of every other grading host class.
export type Runtime = {commit: Str, sha256: Str, hosts: Map[Pin]}

## Where an expectation comes from: "firecracker" when the reference printed it,
## "contract" when it was written from docs/parity.md. hosts holds, for a case
## whose expected value depends on the grading host, the transcript that host
## requires; other hosts use transcript.
export type Expected = {source: Str, transcript: List[Str], hosts: Map[List[Str]]? = null}

## The frozen expectations and the digests of the guest files they were taken with.
export type Frozen = {files: Map[Str], cases: Map[Expected]}

type Owner = {cases: List[Str]}
type Plan = {units: Map[Owner]}

# Cases of the host that runs the evaluator have no profile in their name.
const PROFILE = "L-X86:"

## Reads the pinned runtime of an evaluator tree.
export proc runtime(home: Path) -> Result[Runtime, Error] { json.read(home / "runtime.json")?.require_exact(Runtime) }

## The grading host class of this process: Apple Silicon runs the M-ARM profiles
## and every other host the L-X86 and U ones.
export proc host() -> Result[Str, Error] {
  let info = system.uname()?
  Ok(if info.sysname == "Darwin" { "darwin-arm64" } else { "linux-x86_64" })
}

## The runtime pin of one host class. The top-level pin is the Linux x86-64 one.
export proc pin_of(home: Path, host: Str) -> Result[Pin, Error] {
  let pinned = runtime(home)?
  if host in pinned.hosts { return Ok(pinned.hosts[host]) }
  Ok(Pin(commit: pinned.commit, sha256: pinned.sha256))
}

## The runtime pin of the host that runs this script.
export proc pin(home: Path) -> Result[Pin, Error] { pin_of(home, host()?) }

## The host class that grades a case profile; empty when no host grades it yet.
export pure owner(profile: Str) -> Str {
  if profile == "M-ARM" { return "darwin-arm64" }
  if profile == "L-X86" or profile == "U" { return "linux-x86_64" }
  ""
}

## Reads the frozen expectations of an evaluator tree.
export proc frozen(home: Path) -> Result[Frozen, Error] { json.read(home / "expected.json")?.require_exact(Frozen) }

## What a case must print on a grading host: the transcript expected.hosts names
## for it, and expected.transcript where the host has none.
export pure expected_for(expected: Expected, host: Str) -> List[Str] {
  if let hosts = expected.hosts {
    if let Ok(lines) = hosts.get(host) { return lines }
  }
  expected.transcript
}

## All required case IDs of an evaluator tree, with their profiles.
export proc required(home: Path) -> Result[List[Str], Error] {
  Ok(collect { for unit in json.read(home / "plan.json")?.require(Plan)?.units { yield @unit.value.cases } })
}

## Why no case can be played for an ID yet; null when one can.
export pure blocked(reasons: Map[Str], id: Str) -> Str? {
  for {key, value} in reasons { if id.starts_with(key) { return value } }
  null
}

## The name play.xsh knows a required case by.
export pure name(id: Str) -> Str { if id.starts_with(PROFILE) { id[PROFILE.byte_len()..] } else { id } }

## The directory that fixtures.xsh fills for an evaluator tree. Other guests or
## pins get another directory.
export proc files(home: Path) -> Result[Path, Error] {
  let sources = [@(fs.children(home / "guest")? |> sort-by .name |> collect), {path: home / "fixtures.json"}]
  let digests = [hash.sha256(source.path)?.hex() for source in sources]
  Ok(fp"{env.get("HOME")?}/.cache/xvmm/files-{hash.sha256(bytes.from_text(digests.join(" "))).hex()[..16]}")
}

## The digest that identifies a transcript in a report.
export pure digest(transcript: Str) -> Str { hash.sha256(bytes.from_text(transcript)).hex() }

## Where two transcripts part, in one line.
export pure difference(expected: Str, observed: Str) -> Str {
  let wanted = expected.lines()
  let got = observed.lines()
  for index in range(wanted.len()) {
    if index >= got.len() { return f"line {index + 1}: expected {wanted[index]}, but the transcript ends" }
    if wanted[index] != got[index] { return f"line {index + 1}: expected {wanted[index]}, observed {got[index]}" }
  }
  f"line {wanted.len() + 1}: expected the end, observed {got[wanted.len()]}"
}
