use lib.laputa_result

type Case = {transcript: List[Str]}
type Frozen = {cases: Map[Case]}
let frozen = json.read(p"conformance/expected.json")?.require(Frozen)?.cases
let restore = frozen["L-X86:CONSUMER/linux-restore"].transcript.join("\n")
let isolation = frozen["L-X86:CONSUMER/linux-isolation"].transcript.join("\n")
let tests = ["tests/system/trust_guest.xsh::firecracker_restores_share_no_writable_state_or_identity"]
laputa_result.check(restore, tests, laputa_result.Restore)
laputa_result.check(isolation, tests, laputa_result.Isolation)
laputa_result.check(frozen["L-X86:CONSUMER/cold-asterinas"].transcript.join("\n"), [], laputa_result.Harness)
assert laputa_result.check("exit 0", [], laputa_result.Harness) is Err(_)
assert laputa_result.check(restore, tests, laputa_result.Isolation) is Err(_)
assert laputa_result.check(isolation, tests, laputa_result.Restore) is Err(_)
assert laputa_result.check(restore, ["different"], laputa_result.Restore) is Err(_)
for ending in ["exit 1", "still running", "exit 124"] {
  assert laputa_result.check(isolation.replace("exit 0", with: ending), tests, laputa_result.Isolation) is Err(_)
}
assert laputa_result.check(isolation.replace("0 skipped", with: "1 skipped"), tests, laputa_result.Isolation) is Err(_)
assert laputa_result.check(restore.replace("BARRIER_READY", with: "CUT witness"), tests, laputa_result.Restore) is Err(_)
let asterinas_tests = ["tests/system/asterinas_trust_guest.xsh::asterinas_restores_share_no_writable_state_or_identity"]
let asterinas_restore = "running 1 tests\ntests/system/asterinas_trust_guest.xsh::asterinas_restores_share_no_writable_state_or_identity ... ok\ntest result: ok. 1 passed; 0 failed; 0 skipped\nwork\nLAPUTA_ASTERINAS_TRUST BARRIER_READY\na\nLAPUTA_ASTERINAS_TRUST CUT witness\nb\nLAPUTA_ASTERINAS_TRUST CUT witness\nexit 0"
laputa_result.check(asterinas_restore, asterinas_tests, laputa_result.Restore)
assert laputa_result.check(asterinas_restore.replace("LAPUTA_ASTERINAS_TRUST BARRIER_READY", with: "LAPUTA_TRUST_CUT BARRIER_READY"), asterinas_tests, laputa_result.Restore) is Err(_)
assert laputa_result.check(restore, asterinas_tests, laputa_result.Restore) is Err(_)
print "Laputa result controls passed"
