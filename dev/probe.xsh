use witness

const FC = "2f356bb4eeb6b2a2d7985825f68d88025a15d61b3018143c641c692de9da7c7a"

type Asset = {url: Str, size: Int, sha256: Str}

proc verify(file: Path, digest: Str) {
  fail f"pin mismatch {file}" unless hash.sha256(file)?.hex() == digest
}

proc unpack(asset: Asset, cache: Path, dest: Path) {
  let file = cache / asset.sha256
  if !file.exists()? {
    let part = fs.temp_sibling(file)?
    defer part.remove()
    let _ = net.download({url: asset.url, dest: part, fail_status: true, redirects: 10,
                          connect_timeout: 10s, headers_timeout: 15s, body_idle_timeout: 20s,
                          max_body_bytes: asset.size + 1})?
    verify(part, asset.sha256)
    part.rename(to: file, overwrite: false)
  }
  verify(file, asset.sha256)
  archive.extract(file, dest, .Tar, links: .Refuse, special: .Refuse, max_output: 134217728)
}

proc hvf(root: Path) {
  let source = root / "native/abi/hvf.c"
  let entitlement = root / "tests/host/hvf.plist"
  let sdk = run.text /usr/bin/xcrun --show-sdk-version
  fail "unqualified SDK" unless sdk.trim() == "27.2"
  run --timeout=30s /usr/bin/clang -Wall -Wextra -Werror -framework Hypervisor $source -o hvf
  let instructions = bytes.from_ints([64, 0, 0, 88, 2, 0, 0, 212])?
  let challenge = random.secure_bytes(8)?
  let reversed = bytes.concat([challenge[7 - i..8 - i] for i in range(8)])
  let page = p"page"
  page.write(bytes.concat([instructions, challenge, bytes.zero(16368)?]))
  let denied = run.capture --text --timeout=10s /usr/bin/env -i ./hvf < $page
  fail "expected HV_DENIED without entitlement" unless denied.status.exited_with(77) and denied.stdout == ""
  run /usr/bin/codesign -s - --entitlements $entitlement hvf
  run /usr/bin/codesign --verify --strict hvf
  let receipt = run.capture --text --timeout=10s /usr/bin/env -i ./hvf < $page
  fail f"HVF run failed {receipt.stderr}" unless receipt.status.ok and receipt.stdout == f"22 {reversed.hex()}\n"
  print f"M-ARM HVF denied-then-signed HVC x0={reversed.hex()} page={hash.sha256(page)?.hex()} binary={hash.sha256(p"hvf")?.hex()}"
}

proc kvm(root: Path, oracle: Bool) {
  let pins = json.decode((root / "sources.lock.json").read_text()?)?.require_exact(Map[Asset])?
  let cache = root / ".work/tmp"
  unpack(pins["crabc"], cache, p"sys")
  let sysroot = p"sys/crabc-static-x86_64-unknown-linux-musl/sysroot"
  let driver = sysroot / "bin/crabc-cc"
  let headers = sysroot / "usr/include"
  let source = root / "native/abi/kvm.c"
  let uapi = root / "native/abi/uapi.h"
  p"uapi".mkdir()
  run ln -s /usr/include/linux /usr/include/asm /usr/include/asm-generic uapi/
  verify(p"/usr/include/linux/kvm.h", "f00a90477dbdb8386b7bdc30c8378115f5c6b8e429a66303e82c34962fe3b2b9")
  verify(p"/usr/include/asm/kvm.h", "3cb456b89ca7ba816638275628a463b803d30f4f974a9331cf4f99f4a64abd91")
  let layout = run.bytes gcc -E -P -nostdinc -Iuapi -x c $uapi
  fail "KVM UAPI mismatch" unless hash.sha256(layout).hex() == "d9c2e362a6b25311ed7da281f0b9b05b7c3cafa8e93233552085da602c10b79a"
  run --timeout=15s gcc -Wall -Wextra -Werror -nostdinc -isystem $headers -idirafter uapi -fno-pie -c $source -o kvm.o
  run --timeout=25s $driver -static --link-receipt link.json kvm.o -o kvm
  let binary = hash.sha256(p"kvm")?.hex()
  let nonce = random.secure_bytes(16)?.hex()
  p"challenge".write(nonce)
  let assembly = root / "tests/host/nonce.S"
  let script = root / "tests/host/nonce.ld"
  verify(p"/usr/bin/as", "265580ed4764cf70606030d6e0df74f029e3184b7261fe5a21007f5a93f791ab")
  verify(p"/usr/bin/ld", "01523bdc496cafab2f4103d7f0b8adfafb6fb3f808f749d20a041b54029c3313")
  verify(p"/usr/bin/objcopy", "05dd6ca4aa9271ca69360dd7ede884388f6c34a6699b06941fa60d51c0b026db")
  run /usr/bin/as --64 $assembly -o guest.o
  run /usr/bin/ld -T $script guest.o -o guest
  run /usr/bin/objcopy -O binary -j .text --pad-to 0x101000 guest page
  let page = p"page"
  fail "wrong guest page size" unless page.read_bytes()?.len() == 4096
  witness.check_binary(p"kvm", binary, FC)
  let receipt = run.capture --text --timeout=5s env -i ./kvm < $page
  let serial = bytes.from_text(f"{nonce}\n")
  fail f"KVM run failed {receipt.stderr}" unless receipt.status.ok and receipt.stderr == ""
  witness.check_io(nonce, receipt.stdout)
  print f"L-X86 KVM immediate-exit-then-run nonce={nonce} guest={hash.sha256(p"guest")?.hex()} binary={binary}"
  if oracle {
    let negative = p"missing-newline"
    run /usr/bin/as --64 --defsym OMIT_NEWLINE=1 $assembly -o negative.o
    run /usr/bin/ld -T $script negative.o -o negative.elf
    run /usr/bin/objcopy -O binary -j .text --pad-to 0x101000 negative.elf $negative
    let faulty = run.capture --text --timeout=5s env -i ./kvm < $negative
    fail "negative guest failed to execute" unless faulty.status.ok and faulty.stderr == ""
    fail "unexpected control trace" unless faulty.stdout == receipt.stdout.replace("1016 10\n", with: "")
    fail "accepted truncated guest output" unless witness.check_io(nonce, faulty.stdout) is Err(_)
    print f"L-X86 rejected truncated serial guest={hash.sha256(negative)?.hex()}"
    unpack(pins["firecracker"], cache, p"reference")
    let fc = p"reference/release-v1.19.0-x86_64/firecracker-v1.19.0-x86_64"
    verify(fc, FC)
    p"config.json".write("""{"boot-source":{"kernel_image_path":"guest","boot_args":"console=ttyS0"},"machine-config":{"vcpu_count":1,"mem_size_mib":64},"drives":[]}""")
    let empty = p"/dev/null"
    for pci in [false, true] {
      let flags = if pci { ["--enable-pci", "--id", "xvmm-test", "--log-path", "guest.log", "--level", "Warning"] } else { ["--level", "Error"] }
      let reply = run.capture --bytes --timeout=5s env -i $fc --no-api --config-file config.json @flags < $empty
      fail f"reference failure pci={pci}" unless reply.status.ok and reply.stdout == serial and reply.stderr.len() == 0
      fail "missing reference log" if pci and !p"guest.log".is_file()?
      print f"L-X86 Firecracker pci={pci} nonce={nonce} guest={hash.sha256(p"guest")?.hex()}"
    }
  }
}

exit 2 unless args == ["abi-probe"] or args == ["oracle"]
let root = process.script_path()?.resolve()?.parent().parent()
let host = run.text uname -sm
tempdir dir {
  cd (dir) {
    if host.trim() == "Linux x86_64" {
      kvm(root, args == ["oracle"])
    } else if host.trim() == "Darwin arm64" and args == ["abi-probe"] {
      hvf(root)
    } else {
      eprint f"blocked on {host}"
      exit 1
    }
  }
}
