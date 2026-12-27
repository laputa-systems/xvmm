use kvm

assert kvm.require_mapping(12, 1, 12288, 4096, true)? == 12288
assert kvm.require_mapping(12, 1, 65536, 65536, false)? == 65536
assert kvm.require_mapping(11, 1, 12288, 4096, true) is Err(_)
assert kvm.require_mapping(12, 0, 12288, 4096, true) is Err(_)
assert kvm.require_mapping(12, 1, 4096, 4096, true) is Err(_)
assert kvm.require_mapping(12, 1, 8193, 4096, true) is Err(_)
assert kvm.require_mapping(12, 1, 8192, 0, true) is Err(_)

if args == ["live"] {
  let fd = unix.open_fd(p"/dev/kvm", write: true)?
  defer unix.close_fd(fd)
  let size = kvm.mapping_size(fd, 4096)?
  print f"KVM mapping size {size}"
} else {
  exit 2 unless args.is_empty()
}
