use hillclimb

exit 2 unless args == ["check"]
let controller = hillclimb.resolve()?
let runtime = applet.current_exe()?
cd (controller) {
  run --timeout=30s $runtime tools/hillclimb/test.xsh
}
print f"shared controller verified {controller} runtime {runtime}"
