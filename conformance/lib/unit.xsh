##! Runs a script of the evaluator against the modules of a candidate, inside
##! the sandbox of a monitor and without /dev/kvm.

use guest
use session

const ENDING = 60000

## What a script printed, its exit status and what it reported as an error.
export type Outcome = {shown: Str, status: Int?, errors: Str}

## Runs units/NAME.xsh in the case directory. A null status means that
## it did not end.
export proc attempt(kit: guest.Kit, name: Str, words: List[Str] = []) -> Result[Outcome, Error] {
  fail "only the source tree of a candidate has modules" unless "/subject/src" in kit.subject.binds
  let units = process.script_path()?.resolve()?.parent() / "units"
  let subject = session.Subject(name:, program: ["/runtime", f"/units/{name}.xsh", "--"], binds: [@kit.subject.binds, units.display(), "/units"], modules: "/units/lib:/subject/src")
  let running = session.open(subject, kit.dir, words, allowance: {kvm: false, network: false})?
  defer session.close(running)?
  let status = session.finished(running, ENDING)?
  Ok(Outcome(shown: session.console(running)?, status:, errors: session.errors(running)?.trim()))
}

## Runs units/NAME.xsh, which must succeed, and returns what it printed.
export proc evaluate(kit: guest.Kit, name: Str, words: List[Str] = []) -> Result[Str, Error] {
  let outcome = attempt(kit, name, words:)?
  fail f"{name} ended with {outcome.status ?? -1}: {outcome.errors}" unless outcome.status == 0
  Ok(outcome.shown)
}
