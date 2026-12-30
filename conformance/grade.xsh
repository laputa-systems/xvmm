##! Grades a candidate: grade.xsh -- TREE HEAD FOCUS, started by verify.xsh. It
##! prints one report of every required case. TREE holds the sources of commit
##! HEAD. With a FOCUS the transcript of that case goes to standard error.

use evidence
use player

type Row = {profile: Str, id: Str, reference: Str, expected: Str, observed: Str, artifact: Str, outcome: Str, reason: Str, applicable: Bool}

const CORPUS = ["blocked.json", "contract.json", "expected.json", "fixtures.json", "plan.json", "upstream.tsv"]
const SECOND = 1000000000
# The controller stops this program after 300 seconds. A case may take 40, one of
# Laputa's 100; those start first and are not repeated.
const LONG = "L-X86:CONSUMER/"
const START_DEADLINE = 190
const RECORDED = "the recorded transcript"

exit 2 unless args.len() == 3
let tree = fp"{args[0]}".resolve()?
let head = args[1]
let focus = args[2]
let home = process.script_path()?.resolve()?.parent()
let begun = time.monotonic()?

proc digest_of(names: List[Path]) -> Result[Str] {
  let lines = [f"{path.relative_to(home)} {hash.sha256(path)?.hex()}" for path in names]
  Ok(evidence.digest(lines.join("\n")))
}

let runtime = applet.current_exe()?
let frozen = evidence.frozen(home)?
let files = evidence.files(home)?

# Checks everything a verdict rests on, before anything of the candidate runs.
proc require_inputs() {
  let pin = evidence.runtime(home)?
  fail f"run this with the pinned runtime, a build of XSH {pin.commit}" unless hash.sha256(runtime)?.hex() == pin.sha256
  # The sandbox holds no other program, so a candidate cannot hand the work to one.
  for entry in fs.walk(tree / "src", gitignore: false, hidden: true)? {
    fail f"{entry.path.relative_to(tree)} is not XSH source" unless entry.kind == "dir" or (entry.kind == "file" and entry.path.ext() == "xsh")
  }
  for {key, value} in frozen.files { fail f"{files / key} is not the file the expectations were taken with" unless hash.sha256(files / key)?.hex() == value }
}

require_inputs()
let ids = evidence.required(home)?
let reasons = json.read(home / "blocked.json")?.require(Map[Str])?
let trusted = fs.walk(home, gitignore: false, hidden: true)? |> where .kind == "file" |> sort-by .path.display() |> collect
let sources = [entry.path for entry in trusted if entry.path.relative_to(home).display() not in CORPUS]
let corpus = [entry.path for entry in trusted if entry.path.relative_to(home).display() in CORPUS]

let subject = player.candidate(runtime, tree)
let known = [id for id in ids if id in frozen.cases]
let long = [id for id in known if id.starts_with(LONG)]
let ordinary = [id for id in known if ! id.starts_with(LONG)]

proc matches(id: Str, played: player.Played) -> Bool { played.failure == "" and played.transcript.lines() == frozen.cases[id].transcript }

var results: Map[player.Played] = {}
let deadline = begun + START_DEADLINE * SECOND
# A consumer case keeps a guest and its snapshot in memory: four at a time fits the admission cap.
let slow = player.play(subject, files, [evidence.name(id) for id in long], jobs: 4, deadline:)?
for index in range(long.len()) { results[long[index]] = slow[index] }
let fast = player.play(subject, files, [evidence.name(id) for id in ordinary], jobs: 6, deadline:)?
for index in range(ordinary.len()) { results[ordinary[index]] = fast[index] }

proc row(id: Str) -> Result[Row] {
  let profile = id.split(":")[0]
  let name = id.split(":")[1]
  guard let expected = frozen.cases.get(id) else {
    guard let reason = evidence.blocked(reasons, id) else { fail f"nothing says what {id} must print" }
    return Ok(Row(profile:, id: name, reference: evidence.digest(f"nothing recorded for {id}"), expected: RECORDED, observed: "", artifact: "", outcome: "blocked", reason:, applicable: true))
  }
  let reference = evidence.digest(expected.transcript.join("\n"))
  let played = results[id]
  if matches(id, played) {
    return Ok(Row(profile:, id: name, reference:, expected: RECORDED, observed: RECORDED, artifact: reference, outcome: "native", reason: "", applicable: true))
  }
  if played.failure != "" {
    let outcome = if "Unsupported" in played.failure { "unsupported" } else { "incorrect" }
    return Ok(Row(profile:, id: name, reference:, expected: RECORDED, observed: "no transcript", artifact: "", outcome:, reason: played.failure, applicable: true))
  }
  Ok(Row(
    profile:, id: name, reference:, expected: RECORDED, observed: "another transcript", artifact: evidence.digest(played.transcript), outcome: "incorrect",
    reason: evidence.difference(expected.transcript.join("\n"), played.transcript), applicable: true,
  ))
}

if focus != "" and focus in results { eprint (if results[focus].failure == "" { results[focus].transcript } else { results[focus].failure }) }
print (json.encode({version: 1, evaluator: digest_of(sources)?, corpus: digest_of(corpus)?, subject: head, cases: [row(id)? for id in ids]})?)
