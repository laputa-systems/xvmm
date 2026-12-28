##! Plays cases against one monitor, each in its own directory.

use catalog
use guest
use session

## The transcript of a case, or why the harness could not produce one. errors is
## what the last monitor of the case wrote to its standard error.
export type Played = {id: Str, transcript: Str, failure: Str, errors: Str, ms: Int}

## The monitor of a source tree, on a pinned runtime.
export pure candidate(runtime: Path, tree: Path) -> session.Subject {
  session.Subject(
    name: "candidate", program: ["/runtime", "/subject/src/main.xsh", "--"],
    binds: [runtime.display(), "/runtime", (tree / "src").display(), "/subject/src"],
  )
}

## The reference monitor.
export pure firecracker(binary: Path) -> session.Subject {
  session.Subject(name: "firecracker", program: ["/runtime"], binds: [binary.display(), "/runtime"])
}

## Plays the cases, several at once, and keeps the order; an ID may repeat. After
## deadline, a time of time.monotonic, no case starts any more.
export proc play(subject: session.Subject, files: Path, ids: List[Str], jobs = 8, deadline: Int? = null) -> Result[List[Played], Error] {
  let base = fp"{env.get("HOME")?}/.s"
  base.mkdir(parents: true)
  let root = base / f"xv{random.secure_bytes(4)?.hex()}"
  root.mkdir()
  defer {
    run rm -rf $root
  }
  # No name begins another: a case looks for its directory among the processes.
  let settled = range(ids.len()) |> par-map(jobs:, settle: true) { |index| one(subject, files, deadline, ids[index], root / f"{10000 + index}")? } |> collect
  Ok([match settled[index] {
    Ok(played) => played
    Err(problem) => Played(id: ids[index], transcript: "", failure: problem.message, errors: "", ms: 0)
  } for index in range(ids.len())])
}

proc one(subject: session.Subject, files: Path, deadline: Int?, id: Str, dir: Path) -> Result[Played] {
  let begun = time.monotonic()?
  if let end = deadline { fail "no time was left for this case" if begun > end }
  dir.mkdir()
  let outcome = catalog.play(id, guest.Kit(subject:, dir:, files:))
  let ms = (time.monotonic()? - begun) / 1000000
  let log = fp"{dir}.run/errors"
  let errors = if log.exists()? { log.read_bytes()?.decode_lossy() } else { "" }
  match outcome {
    Ok(transcript) => Ok(Played(id:, transcript:, failure: "", errors:, ms:))
    Err(problem) => Ok(Played(id:, transcript: "", failure: problem.message, errors:, ms:))
  }
}
