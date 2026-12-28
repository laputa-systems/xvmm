##! Builds laputa.tar, the root directory of the CONSUMER cases: laputa.xsh --
##! LAPUTA XSH TARGET. LAPUTA and XSH are clones that hold the pinned commits.
##! The rest comes from this machine, an x86 Alpine host with the kernel below,
##! so another state of the host gives another archive than the pinned one.

const LAPUTA = "7c26b4094840b12da5868b5111fbaef6dd6bb669"
const PARTS = [
  "ci", "guest", "infra/asterinas", "packages/ca-certificates", "packages/linux", "packages/linux-headers", "pm", "system", "tests", "trust",
  "xinit", "xsht-config.ini",
]
const KERNEL = "7.3.9-0-stable"
const MODULES = [
  "drivers/block/virtio_blk", "drivers/net/net_failover", "drivers/net/virtio_net", "drivers/virtio/virtio", "drivers/virtio/virtio_pci",
  "drivers/virtio/virtio_pci_legacy_dev", "drivers/virtio/virtio_pci_modern_dev", "drivers/virtio/virtio_ring", "fs/ext4/ext4", "fs/jbd2/jbd2",
  "fs/mbcache", "lib/crc/crc16", "net/core/failover",
]
# The harness needs these programs and no others; none of them runs a guest.
const TOOLS = ["/bin/busybox", "/bin/setpriv", "/sbin/mke2fs", "/etc/mke2fs.conf"]
const APPLETS = ["cpio", "env", "gzip", "sh"]
const LIBRARY = rx"/(usr/)?lib/[^ ]+"

proc place(root: Path, file: Path) {
  let target = fp"{root}{file}"
  target.parent().mkdir(parents: true)
  file.resolve()?.copy(to: target, overwrite: true)
}

proc unpack(clone: Path, commit: Str, parts: List[Str], target: Path) {
  let archive = fp"{target}.tar"
  target.mkdir()
  run git -C $clone archive --output $archive $commit @parts
  run tar -C $target -xf $archive
  archive.remove()
}

exit 2 unless args.len() == 3
let target = path.absolute(fp"{args[2]}")?
tempdir temp {
  let root = temp / "root"
  root.mkdir()
  let laputa = root / "laputa"
  unpack(fp"{args[0]}", LAPUTA, PARTS, laputa)
  let locked = [line.split("=")[1] for line in (laputa / "infra/asterinas/inputs.lock").read_text()?.lines() if line.starts_with("XSH_COMMIT=")]
  unpack(fp"{args[1]}", locked[0], ["core"], root / "xsh")
  # This checks the digests that Laputa pins and installs its modules too.
  run sh (laputa / "ci/xsh-release") fetch (root / "host")
  for tool in TOOLS {
    place(root, fp"{tool}")
    if tool.starts_with("/etc") { continue }
    let linked = run.text ldd $tool
    for library in LIBRARY.find(linked) { place(root, fp"{library.text}") }
  }
  for applet in APPLETS { (root / "bin" / applet).symlink(to: p"busybox") }
  place(root, p"/boot/vmlinuz-stable")
  for module in MODULES { place(root, fp"/lib/modules/{KERNEL}/kernel/{module}.ko.gz") }
  (root / "tmp").mkdir()
  let uniform = ["--sort=name", "--mtime=@0", "--owner=0", "--group=0", "--numeric-owner", "--mode=u+w,go-w"]
  run tar -C $root @uniform -cf $target .
}
print f"{hash.sha256(target)?.hex()}  {target}"
