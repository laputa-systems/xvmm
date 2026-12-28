use hillclimb
use witness

exit 2 unless args == ["check"] or args == ["status"] or args == ["preflight"]
let controller = hillclimb.resolve()?
let runtime = applet.current_exe()?
let modules = controller / "tools/hillclimb"
if args != ["status"] {
  witness.controls()
  run --timeout=15s $runtime conformance/review-controls.xsh
  run --timeout=15s $runtime conformance/laputa-controls.xsh
  run --timeout=15s $runtime conformance/publication-controls.xsh
  run --timeout=15s $runtime conformance/task-status-controls.xsh
  env ({XSH_MODULE_PATH: p"src".resolve()?.display()}) {
    run --timeout=10s $runtime tests/host/files.xsh
  }
  cd (controller) {
    run --timeout=30s $runtime tools/hillclimb/test.xsh
    env ({GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1"}) {
      run --timeout=300s $runtime tools/hillclimb/integration.xsh
    }
  }
  print f"shared controller verified {controller} runtime {runtime}"
}
env ({XSH_MODULE_PATH: f"{modules}"}) {
  run --timeout=15s $runtime dev/status.xsh
}
if args == ["preflight"] {
  run --timeout=900s $runtime conformance/controls.xsh -- .
  run --timeout=60s $runtime dev/lanes.xsh -- preflight
}
