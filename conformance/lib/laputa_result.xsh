##! Successful output from the pinned Laputa harness.

const TRACE = ["work", "LAPUTA_TRUST_CUT BARRIER_READY", "a", "LAPUTA_TRUST_CUT CUT witness", "b", "LAPUTA_TRUST_CUT CUT witness"]
const ASTERINAS_TRACE = ["work", "LAPUTA_ASTERINAS_TRUST BARRIER_READY", "a", "LAPUTA_ASTERINAS_TRUST CUT witness", "b", "LAPUTA_ASTERINAS_TRUST CUT witness"]

## The additional evidence observed in the retained guest files.
export enum Witness { Harness, Restore, Isolation }

## Asterinas runs a boot script directly. Linux runs every selected test.
export pure check(shown: Str, tests: List[Str], witness: Witness) -> Result[Unit, Error] {
  let lines = shown.lines()
  fail f"Laputa did not finish successfully: {shown}" unless !lines.is_empty() and lines[-1] == "exit 0"
  if tests.is_empty() {
    fail f"missing Asterinas witness: {shown}" unless "LAPUTA_ASTERINAS_TEST_OK" in lines
    return Ok(())
  }
  let count = tests.len()
  let summary = f"test result: ok. {count} passed; 0 failed; 0 skipped"
  fail f"Laputa did not pass every selected test: {shown}" unless summary in lines
  for id in tests { fail f"missing result for {id}: {shown}" unless f"{id} ... ok" in lines }
  match witness {
    Harness => {}
    Restore => {
      let expected = if "asterinas" in tests[0] { ASTERINAS_TRACE } else { TRACE }
      fail f"missing restore witnesses: {shown}" unless lines.len() >= 7 and lines[-7..-1] == expected
    }
    Isolation => { fail f"missing disk witnesses: {shown}" unless lines[-2] == "both disks differ from each other and the base" }
  }
  Ok(())
}
