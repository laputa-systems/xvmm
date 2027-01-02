##! A monitor ends within ten seconds when the process that started it dies.

let root = process.script_path()?.resolve()?.parent().parent().parent()
let runtime = applet.current_exe()?
let xvmm = root / "src/main.xsh"

proc alive(pid: Int) -> Result[Bool, Error] {
  for entry in process.list()? { if entry.pid == pid { return Ok(true) } }
  Ok(false)
}

proc wait_file(path: Path, ms: Int) -> Result[Bool, Error] {
  var left = ms
  while left > 0 {
    if path.exists()? { return Ok(true) }
    time.sleep(10ms)
    left -= 10
  }
  Ok(false)
}

tempdir dir {
  let parent = dir / "parent.xsh"
  let program = runtime.display()
  let target = xvmm.display()
  let place = dir.display()
  let quoted = json.encode(program)?
  let wanted = json.encode(target)?
  let modules = json.encode(env.get("XSH_MODULE_PATH") ?? f"{root}/src")?
  let home = json.encode(env.get("HOME") ?? "")?
  parent.write(f"""
let child = process.spawn(process.command_argv({quoted}, [{quoted}, {wanted}, "--api-sock", "api.sock", "--level", "Off"], cwd: fp"{place}", env: {{XSH_MODULE_PATH: {modules}, HOME: {home}, PATH: "/usr/bin:/bin:/usr/sbin:/sbin"}}, stderr: fp"{place}/monitor.err"))?
(fp"{place}/child.pid").write(f"{{child.pid}}")
let _ = process.run(process.command_argv("sleep", ["sleep", "30"]))?
""")
  let started = process.spawn(process.command_argv(program, [program, parent.display()], cwd: dir, stderr: dir / "parent.err"))?
  defer { let _ = process.kill(started.pid, "KILL") }
  if !wait_file(dir / "api.sock", 5000)? {
    let one = (dir / "parent.err").read_text()?
    let two = (dir / "monitor.err").read_text()?
    print $one
    print $two
    assert false
  }
  assert wait_file(dir / "child.pid", 5000)?
  let monitor = (dir / "child.pid").read_text()?.trim().parse_int()?
  assert alive(monitor)?
  process.kill(started.pid, "KILL")?
  var left = 10000
  while left > 0 and alive(monitor)? {
    time.sleep(50ms)
    left -= 50
  }
  assert !alive(monitor)?
  if system.uname()?.sysname == "Darwin" { assert !(dir / "api.sock").exists()? }
}
print "the monitor ends with its parent"
