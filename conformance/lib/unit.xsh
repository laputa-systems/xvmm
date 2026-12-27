##! Runs a script of the evaluator against the modules of a candidate, inside
##! the sandbox of a monitor and without /dev/kvm.

use guest
use session

## Runs units/NAME.xsh in the case directory and returns what it printed.
export proc evaluate(kit: guest.Kit, name: Str, words: List[Str] = []) -> Result[Str, Error] {
  fail "only the source tree of a candidate has modules" unless "/subject/src" in kit.subject.binds
  let units = process.script_path()?.resolve()?.parent() / "units"
  let subject = session.Subject(name:, program: ["/runtime", f"/units/{name}.xsh", "--"], binds: [@kit.subject.binds, units.display(), "/units"])
  let running = session.open(subject, kit.dir, words, allowance: {kvm: false, network: false})?
  defer session.close(running)?
  match session.finished(running, 60000)? {
    null => Ok("still running")
    0 => session.console(running)
    status => fail f"{name} ended with {status ?? 0}: {session.errors(running)?.trim()}"
  }
}
