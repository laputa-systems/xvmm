use host.files
use lifecycle.log
use contracts.errors

tempdir dir {
  let name = dir / "log"
  let alias = dir / "link"
  let pipe = dir / "pipe"
  name.write("earlier")
  run ln -s $name $alias
  run mkfifo $pipe
  let initial = log.Log(id: "test", level: log.Off)
  assert log.change(initial, alias, "Info") is Err(_)
  assert name.read_text()? == "earlier"
  assert log.change(initial, pipe, "Info") is Err(_)
  assert files.open(pipe) is Err(errors.VmmError.Invalid)
  if let Err(missing) = files.open(dir / "missing") { assert missing.errno == 2 } else { exit 1 }
  assert files.open(p"/dev/null") is Err(_)
  let opened = files.open(alias)?
  assert opened.read_at(0, 7)? == b"earlier"
  opened.close()
  let writer = log.change(initial, name, "Info", true, true)?
  let held = dir / "held"
  run mv $name $held
  name.write("other")
  log.record(writer, log.Notice, "first")
  let quiet = log.change(writer, null, null, false, false)?
  log.record(quiet, log.Failure, "second")
  log.close(quiet)
  assert held.read_text()? == "[test:INFO:lifecycle/events.xsh] first\n[test] second\n"
  assert name.read_text()? == "other"
  let journal = log.change(initial, name, "Error", show_origin: true)?
  if let Err(problem) = files.open(dir / "missing") {
    log.cleanup(journal, "closing rejected backing", problem, "lifecycle/board.xsh")
    assert name.read_text()? == f"[test:lifecycle/board.xsh] closing rejected backing failed (errno 2): {problem.message}\n"
  } else { exit 1 }
  log.close(journal)
}
print "file and log controls passed"
