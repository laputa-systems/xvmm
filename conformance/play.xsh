##! Prints what a monitor does in some cases: play.xsh -- MONITOR FILES ID...
##! MONITOR is a source tree or the path of a Firecracker binary.

use evidence
use player

let monitor = fp"{args[0]}"
let subject = if monitor.is_dir()? { player.candidate(fp"{evidence.monitor(fp"{process.script_path()?.resolve()?.parent()}")?.path}", monitor.resolve()?) } else { player.firecracker(monitor.resolve()?) }
for played in player.play(subject, fp"{args[1]}", args[2..])? {
  print f"== {played.id} ({played.ms} ms)"
  print (if played.failure == "" { played.transcript } else { f"harness: {played.failure}" })
}
