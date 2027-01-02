##! Builds and drives the nested Linux arm64 VM on an Apple Silicon host, so
##! the arm64 KVM backend can be tested before a native Linux arm64 host grades
##! it (docs/arm64-kvm.md). Results from this VM are nested evidence and never
##! mark an arm64-kvm case native. Run one nested VM at a time.
##!
##!   dev/xvmm-nested.xsh build [OUT]        compile and sign the launcher
##!   dev/xvmm-nested.xsh kernel ZBOOT OUT   unpack the raw arm64 Image from an EFI zboot kernel
##!   dev/xvmm-nested.xsh check              report whether this host supports nesting
##!   dev/xvmm-nested.xsh run ARGS...        boot the VM with the console on stdin/stdout

let root = process.script_path()?.resolve()?.parent().parent()
let outdir = fp"{env.get_or("TMPDIR", f"{root}/.work/tmp")?}/nested"
let launcher = outdir / "vz-run"

const ENTITLEMENTS = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.virtualization</key>
    <true/>
</dict>
</plist>
"""

# Virtualization.framework refuses a VM without this entitlement, so the
# launcher is ad-hoc signed with it after every compile.
proc build() -> Result[Path, Error] {
  outdir.mkdir(parents: true)?
  let source = root / "dev/nested/vz-run.m"
  let plist = outdir / "vz.entitlements"
  plist.write(ENTITLEMENTS)?
  run --timeout=120s /usr/bin/xcrun clang -fobjc-arc -Wall -Wextra -framework Foundation -framework Virtualization -o $launcher $source
  run /usr/bin/codesign -s - --force --entitlements $plist $launcher
  run /usr/bin/codesign --verify --strict $launcher
  Ok(launcher)
}

proc gzip(data: Bytes, at: Int) -> Bool {
  at >= 0 and at + 3 <= data.len() and data[at..at + 3] == b"\x1f\x8b\x08"
}

proc find(data: Bytes, magic: Bytes, limit: Int) -> Int? {
  let end = if data.len() < limit { data.len() } else { limit }
  var at = 0
  while at + magic.len() <= end {
    if data[at..at + magic.len()] == magic { return at }
    at += 1
  }
  null
}

# The EFI zboot header is "MZ" at 0, "zimg" at 4, then the 32-bit payload
# offset (relative to the start of the file) at 8, the payload size at 12, 8
# reserved bytes at 16 and the compression string at 24 (zboot-header.S).
proc extract(zboot: Bytes) -> Result[Bytes, Error] {
  guard let header = find(zboot, b"zimg", 65536) else {
    return Err(error.failure("no EFI zboot header: the kernel may already be a raw Image"))
  }
  guard header + 24 <= zboot.len() else { return Err(error.failure("truncated EFI zboot header")) }
  let offset = bytes.unpack_le(zboot, 4, offset: header + 4)?
  let compressed = bytes.unpack_le(zboot, 4, offset: header + 8)?
  guard compressed > 0 and offset > 0 and offset + compressed <= zboot.len() and gzip(zboot, offset) else {
    return Err(error.failure(f"the zboot payload at {offset} is not a gzip stream of {compressed} bytes"))
  }
  match compression.decompress(zboot[offset..offset + compressed], .Gzip, 268435456) {
    Ok(image) => Ok(image)
    Err(_) => Err(error.failure("the zboot payload did not decompress as one gzip stream"))
  }
}

proc usage() {
  eprint "usage: dev/xvmm-nested.xsh build [OUT] | kernel ZBOOT OUT | check | run ARGS..."
  exit 2
}

proc perform() -> Result[Unit, Error] {
  if args.is_empty() { usage() }
  if args[0] == "build" {
    let out = if args.len() > 1 { fp"{args[1]}" } else { launcher }
    let built = build()?
    if out != launcher { run /bin/cp $built $out }
    print f"built {out}"
    return Ok(())
  }
  if args[0] == "kernel" {
    if args.len() != 3 { usage() }
    let source = fp"{args[1]}"
    let out = fp"{args[2]}"
    let image = extract(source.read_bytes()?)?
    out.write(image)?
    print f"wrote {image.len()} bytes to {out}"
    return Ok(())
  }
  if args[0] == "check" {
    let built = if launcher.exists()? { launcher } else { build()? }
    let done = run.capture --text --timeout=30s $built --check
    print done.stderr.trim()
    if !done.status.ok { exit 1 }
    return Ok(())
  }
  if args[0] == "run" {
    if args.len() < 2 { usage() }
    let built = if launcher.exists()? { launcher } else { build()? }
    run $built @args[1..]
    return Ok(())
  }
  usage()
  Ok(())
}

match perform() {
  Ok(_) => {}
  Err(problem) => {
    eprint f"xvmm-nested.xsh: {problem.message}"
    exit 1
  }
}
