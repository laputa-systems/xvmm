##! Grades a candidate: grade.xsh -- TREE HEAD FOCUS [host-only], started by verify.xsh. It
##! prints one report of every required case. TREE holds the sources of commit
##! HEAD. With a FOCUS the transcript of that case goes to standard error.
##!
##! Each grading host plays the profiles it owns: the Linux x86-64 host plays
##! L-X86 and U, the Apple Silicon host plays M-ARM. A host that is sent cases of
##! another grading host, with frozen transcripts, runs this script there over ssh:
##! XVMM_HVF_HOST names the Apple Silicon host and XVMM_KVM_HOST the Linux one.
##! With host-only it grades its own profiles and leaves the rest blocked, so the
##! host that started it takes only those rows.

use evidence
use lib.host
use player

type Row = {profile: Str, id: Str, reference: Str, expected: Str, observed: Str, artifact: Str, outcome: Str, reason: Str, applicable: Bool}
type Report = {cases: List[Row], derived: Map[Str] = {}}

const CORPUS = ["blocked.json", "contract.json", "expected.json", "fixtures.json", "plan.json", "upstream.tsv"]
const SECOND = 1000000000
# The controller stops this program after 300 seconds. A case may take 40, one of
# Laputa's 100; those start first and are not repeated.
const LONG = "L-X86:CONSUMER/"
const START_DEADLINE = 190
const RECORDED = "the recorded transcript"
const HOST_ONLY = "host-only"
const X86_HOST = "linux-x86_64"
const APPLE_HOST = "darwin-arm64"

exit 2 unless args.len() == 3 or (args.len() == 4 and args[3] == HOST_ONLY)
let tree = fp"{args[0]}".resolve()?
let head = args[1]
let focus = args[2]
let only = args.len() == 4
let home = process.script_path()?.resolve()?.parent()
let begun = time.monotonic()?
let here = evidence.host()?

pure profile_of(id: Str) -> Str { id.split(":")[0] }

# Which host grades the profiles of the other class.
pure peer_of(host: Str) -> Str { if host == APPLE_HOST { X86_HOST } else { APPLE_HOST } }
pure peer_name(peer: Str) -> Str { if peer == APPLE_HOST { "XVMM_HVF_HOST" } else { "XVMM_KVM_HOST" } }

proc digest_of(names: List[Path]) -> Result[Str] {
  let lines = [f"{path.relative_to(home)} {hash.sha256(path)?.hex()}" for path in names]
  Ok(evidence.digest(lines.join("\n")))
}

let runtime = applet.current_exe()?
let frozen = evidence.frozen(home)?
let files = evidence.files(home)?

# Checks everything a verdict rests on, before anything of the candidate runs.
proc require_inputs() {
  let pin = evidence.pin(home)?
  fail f"run this with the pinned runtime, a build of XSH {pin.commit}" unless hash.sha256(runtime)?.hex() == pin.sha256
  # The sandbox holds no other program, so a candidate cannot hand the work to one.
  for entry in fs.walk(tree / "src", gitignore: false, hidden: true)? {
    fail f"{entry.path.relative_to(tree)} is not XSH source" unless entry.kind == "dir" or (entry.kind == "file" and entry.path.ext() == "xsh")
  }
  for {key, value} in frozen.files { fail f"{files / key} is not the file the expectations were taken with" unless hash.sha256(files / key)?.hex() == value }
}

require_inputs()
# On Apple Silicon this is the ad-hoc signed copy of the pinned unsigned release;
# its digest is derived evidence in the report, not the pin.
let monitor = evidence.monitor(home)?
let derived: Map[Str] = if let digest = monitor.derived { {"xsh-signed": digest} } else { {} }
let ids = evidence.required(home)?
let reasons = json.read(home / "blocked.json")?.require(Map[Str])?
let trusted = fs.walk(home, gitignore: false, hidden: true)? |> where .kind == "file" |> sort-by .path.display() |> collect
let sources = [entry.path for entry in trusted if entry.path.relative_to(home).display() not in CORPUS]
let corpus = [entry.path for entry in trusted if entry.path.relative_to(home).display() in CORPUS]

let subject = player.candidate(fp"{monitor.path}", tree)
let mine = [id for id in ids if evidence.owner(profile_of(id)) == here]
let known = [id for id in mine if id in frozen.cases]
let long = [id for id in known if id.starts_with(LONG)]
let ordinary = [id for id in known if ! id.starts_with(LONG)]

proc matches(id: Str, played: player.Played) -> Bool { played.failure == "" and played.transcript.lines() == evidence.expected_for(frozen.cases[id], here) }

var results: Map[player.Played] = {}
let deadline = begun + START_DEADLINE * SECOND
# The consumer cases keep their four-at-a-time cap (the grade's admission is
# three GiB); the ordinary cases fill the remaining workers in parallel, twelve
# on the Linux host and six on the Apple host, whose sandboxed short commands
# allow 1.5 seconds to finish. The controller stops a grade after 300 seconds,
# so the two pools run at once instead of one after the other.
type Lane = {ids: List[Str], width: Int}
let lanes = [Lane(ids: long, width: 4), Lane(ids: ordinary, width: if here == "linux-x86_64" { 12 } else { 6 })]
let runs = lanes |> par-map(jobs: 2, settle: true) { |lane|
  player.play(subject, files, [evidence.name(id) for id in lane.ids], jobs: lane.width, deadline:)?
} |> collect
for index in range(lanes.len()) {
  let played = runs[index]?
  let ids_of = lanes[index].ids
  for at in range(ids_of.len()) { results[ids_of[at]] = played[at] }
}

# Frozen cases of the other grading host are played there, and their rows and
# derived evidence come back.
type Remote = {rows: Map[Row], derived: Map[Str]}

proc aboard() -> Result[Remote, Error] {
  let peer = peer_of(here)
  let outbound = [id for id in ids if evidence.owner(profile_of(id)) == peer and id in frozen.cases]
  var rows: Map[Row] = {}
  var proven: Map[Str] = {}
  if only or outbound.is_empty() { return Ok(Remote(rows:, derived: proven)) }
  let name = env.get(peer_name(peer)) ?? ""
  if name == "" { fail f"set {peer_name(peer)} to the {peer} host that grades {outbound.len()} frozen cases" }
  let captured = host.capture_on(name, peer, home, tree, "grade.xsh", ["candidate", head, "", HOST_ONLY])?
  fail f"grading on {name} failed, exit {captured.status.exit_code()?}: {captured.stderr}" unless captured.status.ok
  let report = json.decode(captured.stdout)?.require(Report)?
  for row in report.cases {
    let id = f"{row.profile}:{row.id}"
    if id in outbound { rows[id] = row }
  }
  fail f"{name} graded {rows.len()} of {outbound.len()} cases sent to it" unless rows.len() == outbound.len()
  for {key, value} in report.derived {
    fail f"both hosts reported derived {key}" if key in proven or key in derived
    proven[key] = value
  }
  Ok(Remote(rows:, derived: proven))
}
let remote = aboard()?
let abroad = remote.rows
let all_derived: Map[Str] = if remote.derived.is_empty() { derived } else if derived.is_empty() { remote.derived } else {
  var merged = derived
  for {key, value} in remote.derived { merged[key] = value }
  merged
}

proc row(id: Str) -> Result[Row] {
  let profile = profile_of(id)
  let name = id.split(":")[1]
  guard let expected = frozen.cases.get(id) else {
    guard let reason = evidence.blocked(reasons, id) else { fail f"nothing says what {id} must print" }
    return Ok(Row(profile:, id: name, reference: evidence.digest(f"nothing recorded for {id}"), expected: RECORDED, observed: "", artifact: "", outcome: "blocked", reason:, applicable: true))
  }
  if id in abroad { return Ok(abroad[id]) }
  let wanted = evidence.expected_for(expected, here)
  let reference = evidence.digest(wanted.join("\n"))
  guard let played = results.get(id) else {
    let reason = if evidence.owner(profile) == "" { evidence.blocked(reasons, id) ?? "no host grades this profile" } else { f"the {evidence.owner(profile)} host grades this case" }
    return Ok(Row(profile:, id: name, reference:, expected: RECORDED, observed: "", artifact: "", outcome: "blocked", reason:, applicable: true))
  }
  if matches(id, played) {
    return Ok(Row(profile:, id: name, reference:, expected: RECORDED, observed: RECORDED, artifact: reference, outcome: "native", reason: "", applicable: true))
  }
  if played.failure != "" {
    let outcome = if "Unsupported" in played.failure { "unsupported" } else { "incorrect" }
    return Ok(Row(profile:, id: name, reference:, expected: RECORDED, observed: "no transcript", artifact: "", outcome:, reason: played.failure, applicable: true))
  }
  Ok(Row(
    profile:, id: name, reference:, expected: RECORDED, observed: "another transcript", artifact: evidence.digest(played.transcript), outcome: "incorrect",
    reason: evidence.difference(wanted.join("\n"), played.transcript), applicable: true,
  ))
}

if focus != "" and focus in results { eprint (if results[focus].failure == "" { results[focus].transcript } else { results[focus].failure }) }
# The derived signed copy must still be the one that was graded.
if let digest = monitor.derived {
  if hash.sha256(fp"{monitor.path}")?.hex() != digest {
    eprint f"the signed monitor {monitor.path} changed while grading"
    exit 2
  }
}
print (json.encode({version: 1, evaluator: digest_of(sources)?, corpus: digest_of(corpus)?, subject: head, derived: all_derived, cases: [row(id)? for id in ids]})?)
