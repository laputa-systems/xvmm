use task_runner

let root = process.script_path()?.resolve()?.parent().parent()
let catalog = task_runner.Catalog(
  steps: [
    task_runner.command("preflight", ["bootstrap/buildlib-tasks", "dev/campaign.xsh", "preflight"], network: true),
    task_runner.command("abi-probe", ["bootstrap/buildlib-tasks", "dev/probe.xsh", "abi-probe"], resources: ["vm"], network: true),
    task_runner.command("oracle", ["bootstrap/buildlib-tasks", "dev/probe.xsh", "oracle"], resources: ["vm"], network: true),
    task_runner.command("controller", ["bootstrap/buildlib-tasks", "dev/campaign.xsh", "check"], network: true),
  ],
  tasks: [
    task_runner.Task(name: "preflight", summary: "require readiness for unattended work", targets: ["preflight"]),
    task_runner.Task(name: "abi-probe", summary: "run the local trusted guest ABI witness", targets: ["abi-probe"]),
    task_runner.Task(name: "oracle", summary: "compare x86 nonce and exit with Firecracker", targets: ["oracle"]),
    task_runner.Task(name: "check", summary: "verify the shared controller and run its controls", targets: ["controller"]),
  ],
)

# A hook cannot set the script's bindings, and its environment writes can fail during `par-map`
# (https://github.com/laputa-systems/xsh/issues/266), so it records its signal in a file for the
# deferred `reraise`.
let interrupted = fs.temp_sibling(fp"{env.get_or("TMPDIR", "/tmp")?}/buildlib-tasks")?
defer task_runner.reraise(interrupted)

on SIGHUP [fs, process, error] {
  interrupted.write("HUP")
  exit 129
}

on SIGINT [fs, process, error] {
  interrupted.write("INT")
  exit 130
}

on SIGQUIT [fs, process, error] {
  interrupted.write("QUIT")
  exit 131
}

on SIGTERM [fs, process, error] {
  interrupted.write("TERM")
  exit 143
}

proc apply(name: Str) {
  task_runner.execute(catalog, root, name)
}

exit task_runner.run_cli(catalog, root, args, apply)?
