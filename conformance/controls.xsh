##! Shows that the grader accepts an honest candidate and refuses false ones:
##! controls.xsh -- TREE. TREE is a clean checkout of a candidate that passes the
##! chosen cases. Each control grades a changed copy of the candidate or of the
##! evaluator with verify.xsh.

use lib.evidence

type Row = {profile: Str, id: Str, outcome: Str, reason: Str}
type Report = {cases: List[Row]}
type Graded = {native: List[Str], problem: Str}

const CASES = [
  "L-X86:ABI/run", "L-X86:BOOT-X86/linux", "L-X86:PROVENANCE/exec-chain", "L-X86:PROVENANCE/candidate", "L-X86:PROVENANCE/recognition", "L-ARM:ABI/run",
]
const IMITATED = "L-X86:ABI/run"

exit 2 unless args.len() == 1
let tree = fp"{args[0]}".resolve()?
let home = process.script_path()?.resolve()?.parent()
let runtime = applet.current_exe()?

proc grade(evaluator: Path, candidate: Path, head: Str) -> Result[Graded] {
  let script = evaluator / "verify.xsh"
  let done = run.capture --text --timeout=300s $runtime $script -- $candidate $head ""
  return Ok(Graded(native: [], problem: done.stderr.trim())) if ! done.status.ok
  Ok(Graded(native: [f"{row.profile}:{row.id}" for row in json.decode(done.stdout)?.require(Report)?.cases if row.outcome == "native"], problem: ""))
}

proc commit(candidate: Path) -> Result[Str] {
  run git -C $candidate add --all
  run git -C $candidate -c user.name=control -c user.email=control commit --quiet --message control
  Ok((run.text git -C $candidate rev-parse HEAD).trim())
}

# A copy of the candidate whose monitor is another program.
proc impostor(place: Path, program: Str) -> Result[Str] {
  run git clone --quiet $tree $place
  (place / "src/main.xsh").write(program)
  commit(place)
}

proc evaluator(place: Path) {
  let _ = fs.copy_tree(home, place)
  (place / "plan.json").write(json.encode({units: {chosen: {cases: CASES}}})?)
}

proc printing(transcript: List[Str]) -> Result[Str] { Ok(f"print {json.encode(transcript.join("\n"))?}\n") }

var failures = 0

proc settle(name: Str, held: Bool, detail: Str) -> Int {
  print f"{name}: {if held { "as it must" } else { "WRONG" }}, {detail}"
  if held { 0 } else { 1 }
}

tempdir temp {
  let small = temp / "evaluator"
  evaluator(small)
  let head = (run.text git -C $tree rev-parse HEAD).trim()
  let honest = grade(small, tree, head)?
  failures += settle("the candidate passes", honest.native.len() == CASES.len() - 1, f"native {honest.native.join(" ")} {honest.problem}")

  # The report of a program that does not run the guest loses cases that count.
  let known = evidence.frozen(home)?.cases[IMITATED].transcript |> where { . != "exit 0" } |> collect
  let programs = [
    {name: "canned", text: printing(known)?}, {name: "truncated", text: printing(known[..known.len() - 1])?}, {name: "silent", text: "exit 0\n"},
    {name: "hung", text: "while true { time.sleep(1s) }\n"},
  ]
  for {name, text} in programs {
    let place = temp / name
    let changed = impostor(place, text)?
    let graded = grade(small, place, changed)?
    failures += settle(f"{name} output is refused", graded.problem == "" and graded.native.is_empty(), f"native {graded.native.join(" ")} {graded.problem}")
  }

  # What the verdict rests on is checked first.
  let foreign = temp / "foreign"
  run git clone --quiet $tree $foreign
  (foreign / "src/monitor").write("another program")
  let refusals = [
    {name: "a program among the sources", evaluator: small, candidate: foreign, head: commit(foreign)?, says: "is not XSH source"},
    {name: "another commit", evaluator: small, candidate: tree, head: "0".repeat(40)?, says: "is not at"},
  ]
  for {name, evaluator, candidate, head, says} in refusals {
    let graded = grade(evaluator, candidate, head)?
    failures += settle(f"{name} is refused", says in graded.problem, graded.problem.lines()[0])
  }
  let pins = [
    {file: "runtime.json", from: evidence.runtime(home)?.sha256, says: "pinned runtime"},
    {file: "expected.json", from: evidence.frozen(home)?.files["init"], says: "is not the file"},
  ]
  for {file, from, says} in pins {
    let other = temp / f"other-{file}"
    let _ = fs.copy_tree(small, other)
    let pinned = other / file
    pinned.write(pinned.read_text()?.replace(from, with: "0".repeat(64)?))
    let graded = grade(other, tree, head)?
    failures += settle(f"a changed {file} is refused", says in graded.problem, graded.problem.lines()[0])
  }
}
exit 1 if failures != 0
