use hillclimb
use witness

exit 2 unless args == ["check"] or args == ["status"] or args == ["preflight"]
let controller = hillclimb.resolve()?
let runtime = applet.current_exe()?
let modules = controller / "tools/hillclimb"
if args != ["status"] {
  let host_modules = p"src/host".resolve()?
  env ({XSH_MODULE_PATH: f"{host_modules}"}) {
    run --timeout=5s $runtime tests/host/kvm-query.xsh
  }
  witness.controls()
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
exit 1 if args == ["preflight"]
