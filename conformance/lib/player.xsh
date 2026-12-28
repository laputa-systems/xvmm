##! Plays cases against one monitor, each in its own directory.

use catalog
use guest
use session

## The transcript of a case, or why the harness could not produce one.
export type Played = {id: Str, transcript: Str, failure: Str, ms: Int}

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

## Plays the cases, several at once, and keeps the order.
export proc play(subject: session.Subject, files: Path, ids: List[Str], jobs = 8) -> Result[List[Played], Error] {
  let base = fp"{env.get("HOME")?}/.s"
  base.mkdir(parents: true)
  let root = base / f"xv{random.secure_bytes(4)?.hex()}"
  root.mkdir()
  defer {
    run rm -rf $root
  }
  let settled = ids |> par-map(jobs:, settle: true) { |id| one(subject, files, id, root / id.replace("/", with: "-").replace(":", with: "-"))? } |> collect
  Ok([match settled[index] {
    Ok(played) => played
    Err(problem) => Played(id: ids[index], transcript: "", failure: problem.message, ms: 0)
  } for index in range(ids.len())])
}

proc one(subject: session.Subject, files: Path, id: Str, dir: Path) -> Result[Played] {
  dir.mkdir()
  let begun = time.monotonic()?
  let outcome = catalog.play(id, guest.Kit(subject:, dir:, files:))
  let ms = (time.monotonic()? - begun) / 1000000
  match outcome {
    Ok(transcript) => Ok(Played(id:, transcript:, failure: "", ms:))
    Err(problem) => Ok(Played(id:, transcript: "", failure: problem.message, ms:))
  }
}
