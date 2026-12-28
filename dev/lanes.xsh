##! Runs the campaign: lanes.xsh COMMAND ...
##!
##!   init                       grade HEAD and open the campaign
##!   status                     what counts, what is claimed and what is ready
##!   claim UNIT                 give the unit a lane, .work/wt/UNIT on lane/UNIT
##!   grade UNIT                 grade the lane as landing would, without effect
##!   review WHAT                print the report header for a unit, epoch or evaluator
##!   approve WHAT AUTHOR REVIEWER FILE
##!                              sign the independent review in FILE
##!   land UNIT                  move the lane to main, grade it and advance main
##!   release UNIT               give up a claim; the lane stays
##!   epoch                      adopt HEAD with another evaluator or other shared files
##!   publish                    push main to origin
##!   preflight                  whether the evidence for opening lanes is complete
##!
##! Landed state, reviews and the signing key are in ~/.local/state/xvmm, or where
##! XVMM_STATE says. See docs/lanes.md.

use hillclimb

type Case = {profile: Str, id: Str, outcome: Str, reason: Str}
type Report = {cases: List[Case]}
type Receipt = {base: Str, head: Str, controller: Str, approved: Bool, reviewer: Str, evidence: Str}
type Delta = {required: Int, native: Int, gained: List[Str], remaining: List[Str]}
type Scope = {paths: List[Str], cases: List[Str]}
type Plan = {units: Map[Scope]}
type Brief = {unit: Str, scope: Scope, remaining: List[Str], incorrect: Int}
type Lease = {base: Str, nonce: Str}
type Overview = {base: Str, controller: Str, claims: Map[Lease], delta: Delta, ready: List[Brief]}

const MAIN = "refs/heads/main"
const STATE = "refs/hillclimb/state"
const LANDED = "refs/xvmm/main"
# What an epoch replaces, kept until the new one stands.
const PENDING = "refs/xvmm/pending"
const SAVED = ["base", "evaluator", "state", "report"]
# The unit whose cases prove the first landing.
const FIRST = "host"
const USAGE = "lanes.xsh init | status | claim UNIT | grade UNIT | review WHAT | approve WHAT AUTHOR REVIEWER FILE | land UNIT | release UNIT | epoch | publish | preflight"

let root = process.script_path()?.resolve()?.parent().parent()
let state = fp"{env.get_or("XVMM_STATE", f"{env.get("HOME")?}/.local/state/xvmm")?}"
let store = state / "store.git"
let trust = state / "trust"
let key = state / "key"
let runtime = applet.current_exe()?
let controller = cd (root) { hillclimb.resolve()? }?

proc revision(repository: Path, name: Str) -> Result[Str] { Ok((run.text git -C $repository rev-parse --verify --quiet $name).trim()) }

proc control(words: List[Str]) -> Result[Str] {
  let runner = controller / "tools/hillclimb/runner.xsh"
  let done = run.capture --text $runtime $runner -- $store $trust @words
  fail (reason(done.stderr)) unless done.status.ok
  Ok(done.stdout)
}

# What went wrong, without where in the scripts it was noticed.
pure reason(text: Str) -> Str {
  let lines = text.trim().lines()
  let end = [index for index in range(lines.len()) if lines[index].starts_with("executable: ")].get(0) ?? lines.len()
  lines[..end].join("\n").replace("err: validation: ", with: "")
}

proc overview() -> Result[Overview] {
  fail "an epoch was interrupted; run epoch again" if pending()? != null
  Ok(json.decode(control(["status"])?)?.require(Overview)?)
}

# The main that an unfinished epoch started from.
proc pending() -> Result[Str?] {
  let name = f"{PENDING}/base"
  let found = run.capture --text git -C $store rev-parse --verify --quiet $name
  Ok(if found.status.ok { found.stdout.trim() } else { null })
}

proc graded(base: Str) -> Result[List[Case]] {
  let text = run.text git -C $store cat-file blob f"refs/hillclimb/reports/{base}"
  Ok(json.decode(text)?.require(Report)?.cases)
}

# The cases that count at a landed commit.
proc natives(base: Str) -> Result[List[Str]] { Ok([f"{row.profile}:{row.id}" for row in graded(base)? if row.outcome == "native"]) }

# Makes the evaluator of a commit the one that grades. The same tree gives the
# same commit everywhere.
proc adopt(commit: Str) {
  if ! trust.exists()? { run git init --quiet --initial-branch main $trust }
  run git -C $trust fetch --quiet --no-tags $root $commit
  # An evaluator that did not change keeps its approval.
  if let Ok(current) = revision(trust, f"{MAIN}^{{tree}}") { return Ok(()) if current == revision(trust, f"{commit}:conformance")? }
  let date = (run.text git -C $root show --no-patch --format=%cI $commit).trim()
  let who = {name: "xvmm", email: "xvmm"}
  let adopted = env ({
    GIT_AUTHOR_NAME: who.name, GIT_AUTHOR_EMAIL: who.email, GIT_AUTHOR_DATE: date,
    GIT_COMMITTER_NAME: who.name, GIT_COMMITTER_EMAIL: who.email, GIT_COMMITTER_DATE: date,
  }) { (run.text git -C $trust commit-tree f"{commit}:conformance" -m f"evaluator of {commit}").trim() }?
  run git -C $trust update-ref $MAIN $adopted
}

# HEAD of this clone, when nothing in it is left uncommitted.
proc committed() -> Result[Str] {
  fail "commit or remove the changes in this tree first" unless (run.text git -C $root status --porcelain --untracked-files=all).is_empty()
  revision(root, "HEAD")
}

proc open() {
  fail f"{store} exists; use epoch to change the evaluator" if store.exists()?
  let head = committed()?
  state.mkdir(parents: true)
  run chmod 700 $state
  if ! key.exists()? { run ssh-keygen -q -t ed25519 -N "" -C xvmm-coordinator -f $key }
  let signer = f"xvmm-coordinator namespaces=\"xvmm-review\" {(state / "key.pub").read_text()?.trim()}"
  fail f"commit conformance/reviewers with the line {signer}" unless signer in (root / "conformance/reviewers").read_text()?
  run git init --quiet --bare --ref-format=reftable --initial-branch main $store
  run git -C $store fetch --quiet --no-tags $root f"{head}:{MAIN}"
  adopt(head)
  let opened = control(["init"])
  if opened is Err(_) { store.remove() }
  let _ = opened?
  show()
}

proc show() {
  let {base, claims, delta, ready, ..} = overview()?
  print f"main {base}: {delta.native} of {delta.required} cases count"
  let passed = natives(base)?
  let plan = json.read(root / "conformance/plan.json")?.require(Plan)?
  for {key, value} in plan.units {
    let done = [id for id in value.cases if id in passed].len()
    let phase = if key in claims { "claimed" } else if done == value.cases.len() { "complete" } else if ready |> any { .unit == key } { "ready" } else { "waits" }
    print f"  {key}: {done} of {value.cases.len()}, {phase}"
  }
}

proc lane(unit: Str) -> Result[Path] {
  fail f"{unit} is no unit name" unless rx"^[a-z][a-z0-9-]*$".matches(unit)
  Ok(root / ".work/wt" / unit)
}

# Claims the unit for the current main. A claim goes stale with every landing.
proc hold(unit: Str) -> Result[Str] {
  let {base, claims, ..} = overview()?
  if unit in claims {
    if claims[unit].base == base { return Ok(claims[unit].nonce) }
    let _ = control(["recover", "--unit", unit, "--lease", claims[unit].nonce])?
  }
  let _ = control(["claim", "--unit", unit])?
  Ok(overview()?.claims[unit].nonce)
}

# Moves the lane onto main and gives its head to the store.
proc align(unit: Str) -> Result[Str] {
  let place = lane(unit)?
  fail f"{unit} has no lane; claim it" unless place.exists()?
  fail f"uncommitted work in {place}" unless (run.text git -C $place status --porcelain --untracked-files=all).is_empty()
  run git -C $root fetch --quiet --no-tags $store f"+{MAIN}:{LANDED}"
  let moved = run.capture --text git -C $place rebase --quiet $LANDED
  if ! moved.status.ok {
    run git -C $place rebase --abort
    fail f"{unit} conflicts with main: {moved.stderr.trim()}"
  }
  run git -C $store fetch --quiet --no-tags $root f"+refs/heads/lane/{unit}:refs/heads/lane/{unit}"
  revision(place, "HEAD")
}

proc begin(unit: Str) {
  require_evaluator()
  let place = lane(unit)?
  let manifest = run.text git -C $trust show HEAD:plan.json
  let scope = json.decode(manifest)?.require(Plan)?.units[unit]
  let rows = graded(revision(store, MAIN)?)?
  let blocked = [f"{row.profile}:{row.id}" for row in rows if row.outcome == "blocked" and f"{row.profile}:{row.id}" in scope.cases]
  fail f"{unit} needs frozen cases: {blocked.join(" ")}" unless blocked.is_empty()
  let _ = hold(unit)?
  if ! place.exists()? {
    run git -C $root fetch --quiet --no-tags $store f"+{MAIN}:{LANDED}"
    run git -C $root worktree add --quiet -b f"lane/{unit}" $place $LANDED
  }
  let passed = [f"{row.profile}:{row.id}" for row in rows if row.outcome == "native"]
  print f"unit {unit}"
  print f"tree {place}"
  print f"may change {scope.paths.join(" ")}"
  print f"open {[id for id in scope.cases if id not in passed].join(" ")}"
}

proc attempt(words: List[Str]) -> Result[Delta] { json.decode(control(words)?)?.require(Delta) }

proc tell(unit: Str, delta: Delta) {
  let scope = json.read(root / "conformance/plan.json")?.require(Plan)?.units[unit]
  let left = [id for id in scope.cases if id in delta.remaining]
  print f"gained {delta.gained.len()}: {delta.gained.join(" ")}"
  print f"open {left.len()}: {left.join(" ")}"
}

proc grade(unit: Str) { tell(unit, attempt(["run", "--head", align(unit)?])?) }

type Target = {base: Str, head: Str, evaluator: Str}

proc target(what: Str) -> Result[Target] {
  let evaluator = revision(trust, "HEAD")?
  let main = revision(store, MAIN)?
  let head = match what {
    "evaluator" => stored_evaluator()?
    "epoch" => offered()?
    else => align(what)?
  }
  let base = if what == "evaluator" { head } else { main }
  Ok(Target(base:, head:, evaluator:))
}

proc review(what: Str) {
  let {base, head, evaluator} = target(what)?
  print f"{base} {head} {evaluator}"
}

proc approve(what: Str, author: Str, reviewer: Str, text: Path) {
  let {base, head, evaluator} = target(what)?
  let script = root / "conformance/sign.xsh"
  run $runtime $script -- $key $store $base $head $evaluator $author $reviewer $text
  print f"approved {base}..{head}"
}

# The commit of the evaluator, which the store has to know for an approval.
proc stored_evaluator() -> Result[Str] {
  run git -C $store fetch --quiet --no-tags $trust f"+{MAIN}:refs/xvmm/evaluator"
  revision(store, "refs/xvmm/evaluator")
}

proc receipt(base: Str, head: Str) -> Result[Receipt] {
  let script = root / "conformance/review.xsh"
  let evaluator = revision(trust, "HEAD")?
  let asked = run.capture --text $runtime $script -- $store $base $head $evaluator
  fail (reason(asked.stderr)) unless asked.status.ok
  json.decode(asked.stdout)?.require_exact(Receipt)
}

proc require_approval(base: Str, head: Str) {
  let _ = receipt(base, head)?
}

# No lane is worth its work under an evaluator that nobody reviewed.
proc require_evaluator() {
  let evaluator = stored_evaluator()?
  if let Err(problem) = require_approval(evaluator, evaluator) { fail f"the evaluator: {problem.message}" }
}

proc land(unit: Str) {
  require_evaluator()
  let head = align(unit)?
  # The controller asks again after it graded; this only saves the time.
  require_approval(revision(store, MAIN)?, head)
  let lease = hold(unit)?
  tell(unit, attempt(["land", "--unit", unit, "--head", head, "--lease", lease])?)
  run git -C $root fetch --quiet --no-tags $store f"+{MAIN}:{LANDED}"
  print f"main is {head}"
}

proc release(unit: Str) {
  guard let held = overview()?.claims.get(unit) else { fail f"nobody holds {unit}" }
  let _ = control(["recover", "--unit", unit, "--lease", held.nonce])?
}

# HEAD of this clone, in the store as well.
proc offered() -> Result[Str] {
  let head = committed()?
  run git -C $store fetch --quiet --no-tags $root f"+{head}:refs/xvmm/next"
  Ok(head)
}

pure inventory(manifest: Str) -> Result[List[Str]] {
  let plan = json.decode(manifest)?.require(Plan)?
  let ids = collect { for unit in plan.units { yield @unit.value.cases } }
  Ok(ids |> sort |> collect)
}

# Replaces main and the evaluator. Every case that counted must still count.
proc renew() {
  if pending()? != null { restore() }
  let head = offered()?
  let base = revision(store, MAIN)?
  let evaluator = revision(trust, "HEAD")?
  run git -C $store merge-base --is-ancestor $base $head
  let previous = run.text git -C $trust show HEAD:plan.json
  let proposed = run.text git -C $store show f"{head}:conformance/plan.json"
  fail "epoch changes required case IDs" unless inventory(previous)? == inventory(proposed)?
  require_approval(base, head)
  let before = natives(base)?
  let place = f"refs/xvmm/epochs/{evaluator}-{base}"
  let state = revision(store, STATE)?
  let report = revision(store, f"refs/hillclimb/reports/{base}")?
  let _ = stored_evaluator()?
  transact([
    f"update {place}/state {state}", f"update {place}/report {report}",
    f"create {PENDING}/base {base}", f"create {PENDING}/evaluator {evaluator}", f"create {PENDING}/state {state}", f"create {PENDING}/report {report}",
    f"delete {STATE}", f"delete refs/hillclimb/reports/{base}", f"update {MAIN} {head} {base}",
  ])
  let lost = regrade(head, before)
  if let Ok([]) = lost {
    transact([f"delete {PENDING}/{name}" for name in SAVED])
    return show()
  }
  restore()
  fail f"the new epoch loses {lost?.join(" ")}"
}

# Which of the cases no longer count at head.
proc regrade(head: Str, before: List[Str]) -> Result[List[Str]] {
  adopt(head)
  let _ = control(["init"])?
  let passed = natives(head)?
  Ok([id for id in before if id not in passed])
}

# Puts back what an unfinished epoch replaced.
proc restore() {
  let main = revision(store, MAIN)?
  let base = revision(store, f"{PENDING}/base")?
  run git -C $trust update-ref $MAIN (revision(store, f"{PENDING}/evaluator")?)
  # Zeros say that the reference must not exist afterwards.
  transact([
    f"update refs/hillclimb/reports/{main} {"0".repeat(40)?}", f"update {MAIN} {base}", f"update {STATE} {revision(store, f"{PENDING}/state")?}",
    f"update refs/hillclimb/reports/{base} {revision(store, f"{PENDING}/report")?}", @[f"delete {PENDING}/{name}" for name in SAVED],
  ])
}

proc transact(changes: List[Str]) {
  let text = bytes.from_text(f"{changes.join("\n")}\n")
  let _ = process.run(process.command_argv("git", ["git", "-C", store.display(), "update-ref", "--stdin"], stdin: text, accept: [0]))?
}

proc publish() {
  let settled = overview()?
  require_evaluator()
  let origin = (run.text git -C $root remote get-url --push origin).trim()
  run git -C $store push --quiet $origin f"{settled.base}:{MAIN}"
}

proc ratchet(head: Str) {
  let stored = run.capture --text git -C $store cat-file blob f"refs/hillclimb/reviews/{head}"
  fail "preflight needs a reviewed landing after init or epoch" unless stored.status.ok
  let review = json.decode(stored.stdout)?.require_exact(Receipt)?
  let base = review.base
  fail "the landing review changed" unless review == receipt(base, head)?
  let proof = root / "dev/ratchet.xsh"
  tempdir temp {
    let before = temp / "before"
    let after = temp / "after"
    run git -C $store cat-file blob f"refs/hillclimb/reports/{base}" > $before
    run git -C $store cat-file blob f"refs/hillclimb/reports/{head}" > $after
    env ({XSH_MODULE_PATH: f"{controller / "tools/hillclimb"}"}) {
      run $runtime $proof -- $before $base $after $head
    }
  }
}

proc preflight() {
  fail "open the campaign with init first" unless store.exists()?
  let settled = overview()?
  let head = committed()?
  fail "main is not this commit; use epoch" unless settled.base == head
  fail "another evaluator grades; use epoch" unless revision(root, "HEAD:conformance")? == revision(trust, "HEAD^{tree}")?
  require_evaluator()
  let passed = natives(head)?
  let lost = [id for id in json.read(root / "conformance/plan.json")?.require(Plan)?.units[FIRST].cases if id not in passed]
  fail f"the first unit is open: {lost.join(" ")}" unless lost.is_empty()
  ratchet(head)
  show()
  print "The evidence is complete. The owner decides whether lanes open."
}

proc perform() {
  match args {
    ["init"] => open()
    ["status"] => show()
    ["claim", unit] => begin(unit)
    ["grade", unit] => grade(unit)
    ["review", what] => review(what)
    ["approve", what, author, reviewer, text] => approve(what, author, reviewer, fp"{text}")
    ["land", unit] => land(unit)
    ["release", unit] => release(unit)
    ["epoch"] => renew()
    ["publish"] => publish()
    ["preflight"] => preflight()
    else => {
      eprint (USAGE)
      exit 2
    }
  }
}

if let Err(problem) = perform() {
  eprint f"lanes.xsh: {problem.message}"
  exit 1
}
