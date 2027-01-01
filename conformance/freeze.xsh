##! Prints what every case must print: freeze.xsh -- FIRECRACKER. The cases of
##! contract.json keep their written transcripts. All others come from two equal
##! runs of the reference, so run it on a quiet x86 KVM host after fixtures.xsh.

use evidence
use player

exit 2 unless args.len() == 1
let home = process.script_path()?.resolve()?.parent()
let files = evidence.files(home)?
let written = json.read(home / "contract.json")?.require(Map[List[Str]])?
let reasons = json.read(home / "blocked.json")?.require(Map[Str])?
let previous = evidence.frozen(home)?
let ids = [id for id in evidence.required(home)? if evidence.blocked(reasons, id) == null]
let recorded = [id for id in ids if id not in written]
let unknown = [f"contract.json has the unknown case {id}" for id in written.keys() if id not in ids]
let subject = player.firecracker(fp"{args[0]}".resolve()?)
let first = player.play(subject, files, [evidence.name(id) for id in recorded])?
let second = player.play(subject, files, [evidence.name(id) for id in recorded])?

var cases: Map[evidence.Expected] = {}
var problems = unknown
for index in range(recorded.len()) {
  let id = recorded[index]
  let {transcript, failure, ..} = first[index]
  if failure != "" { problems += [f"{id}: {failure}"] }
  let again = second[index].transcript
  if second[index].failure != "" { problems += [f"{id} second run: {second[index].failure}"] }
  if transcript != again { problems += [f"{id} differs between two runs\n-- first\n{transcript}\n-- second\n{again}"] }
  cases[id] = evidence.Expected(source: "firecracker", transcript: transcript.lines())
}
for {key, value} in written {
  # A contract case keeps the per-host transcripts of the expectations it replaces.
  var hosts: Map[List[Str]]? = null
  if let Ok(before) = previous.cases.get(key) { hosts = before.hosts }
  cases[key] = evidence.Expected(source: "contract", transcript: value, hosts:)
}
if ! problems.is_empty() {
  eprint (problems.join("\n"))
  exit 1
}
var digests: Map[Str] = {}
for entry in fs.children(files)? |> sort-by .name { digests[entry.name] = hash.sha256(entry.path)?.hex() }
# One case to a line, so that a change of the expectations can be reviewed.
let lines = [f"{json.encode(key)?}: {json.encode(value)?}" for {key, value} in cases]
print f"{{\"files\": {json.encode(digests)?}, \"cases\": {{\n{lines.join(",\n")}\n}}}}"
