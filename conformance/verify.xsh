##! The entry the campaign controller calls: verify.xsh -- TREE HEAD FOCUS. It
##! grades the sources of commit HEAD, which must be checked out in TREE, on the
##! KVM host.

use lib.host

exit 2 unless args.len() == 3
let tree = fp"{args[0]}".resolve()?
let head = args[1]
let words = args
let home = process.script_path()?.resolve()?.parent()

proc grade() -> Result[Status] {
  fail f"{tree} is not at {head}" unless (run.text git -C $tree rev-parse HEAD).trim() == head
  tempdir temp {
    let archive = temp / "source.tar"
    run git -C $tree archive --output $archive HEAD src
    let sources = temp / "sources"
    sources.mkdir()
    run tar -C $sources -xf $archive
    host.perform(home, sources, "grade.xsh", ["candidate", head, words[2]])?
  }
}

exit grade()?.exit_code()?
