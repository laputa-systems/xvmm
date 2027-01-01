##! Plays cases of a source tree and shows where they part from the recorded
##! transcripts: try.xsh -- TREE NAME... A name is a case ID or a unit of
##! plan.json. It earns nothing; only verify.xsh grades.

use evidence
use player

type Owner = {cases: List[Str]}
type Plan = {units: Map[Owner]}

const SHOWN = 12

exit 2 unless args.len() > 1
let tree = fp"{args[0]}".resolve()?
let home = process.script_path()?.resolve()?.parent()
let units = json.read(home / "plan.json")?.require(Plan)?.units
let frozen = evidence.frozen(home)?
let reasons = json.read(home / "blocked.json")?.require(Map[Str])?

proc expand(name: Str) -> Result[List[Str]] {
  if name in units { return Ok(units[name].cases) }
  let id = if ":" in name { name } else { f"L-X86:{name}" }
  fail f"{name} is no unit and no case" unless id in evidence.required(home)?
  Ok([id])
}

proc show(expected: List[Str], observed: List[Str]) {
  let length = if expected.len() < observed.len() { expected.len() } else { observed.len() }
  let first = [index for index in range(length) if expected[index] != observed[index]].get(0) ?? length
  let start = if first < 3 { 0 } else { first - 3 }
  for line in expected[start..first] { print f"      {line}" }
  for line in expected[first..] |> take(SHOWN) { print f"    - {line}" }
  for line in observed[first..] |> take(SHOWN) { print f"    + {line}" }
}

let wanted = collect { for name in args[1..] { yield @expand(name)? } }
let playable = [id for id in wanted if id in frozen.cases]
for id in wanted {
  if id not in frozen.cases { print f"-- {id}: blocked, {evidence.blocked(reasons, id) ?? "nothing recorded"}" }
}
# A module that does not check would fail every case that loads it.
let checker = applet.current_exe()?.parent() / "xsht"
let checked = env ({XSH_MODULE_PATH: f"{tree / "src"}"}) {
  let sources = tree / "src"
  run.capture --text $checker check $sources
}?
if ! checked.status.ok {
  print (checked.stderr)
  exit 1
}
let subject = player.candidate(fp"{evidence.monitor(home)?.path}", tree)
let results = player.play(subject, evidence.files(home)?, [evidence.name(id) for id in playable])?
var matching = 0
for index in range(playable.len()) {
  let {transcript, failure, errors, ms, ..} = results[index]
  let id = playable[index]
  let expected = evidence.expected_for(frozen.cases[id], evidence.host()?)
  if failure == "" and transcript.lines() == expected {
    matching += 1
    print f"ok {id} ({ms} ms)"
    continue
  }
  print f"no {id} ({ms} ms)"
  if failure != "" { print f"    {failure}" } else { show(expected, transcript.lines()) }
  if errors != "" and errors.trim() not in failure { print f"    the monitor said: {errors.trim()}" }
}
print f"{matching} of {playable.len()} match"
exit 1 if matching != playable.len()
