##! Linux KVM system descriptor queries for the x86_64 and arm64 UAPI.

const GET_API_VERSION = 44544
const CHECK_EXTENSION = 44547
const GET_VCPU_MMAP_SIZE = 44548
const USER_MEMORY = 3

## The vCPU run area must cover the fixed ABI and the x86 I/O page.
export proc require_mapping(version: Int, user_memory: Int, size: Int, page_size: Int, io_page: Bool) -> Result[Int, Error] {
  fail f"incompatible KVM API {version}" unless version == 12
  fail "missing KVM_CAP_USER_MEMORY" unless user_memory > 0
  fail "invalid host page size" unless page_size in [4096, 16384, 65536]
  let minimum = if io_page { 2 * page_size } else { page_size }
  fail f"invalid KVM vCPU mapping size {size}" unless size >= minimum and size % page_size == 0
  Ok(size)
}

## Check the actual descriptor before creating any VM from it.
export proc mapping_size(fd: Int, page_size: Int) -> Result[Int, Error] {
  let machine = system.uname()?.machine
  fail f"unsupported KVM architecture {machine}" unless machine in ["x86_64", "aarch64"]
  let version = bytes.unpack_le(linux.ioctl(fd, GET_API_VERSION, b"", 4)?, 4)?
  let memory = bytes.unpack_le(linux.ioctl(fd, CHECK_EXTENSION, bytes.pack_le(USER_MEMORY, 4)?, 4)?, 4)?
  let size = bytes.unpack_le(linux.ioctl(fd, GET_VCPU_MMAP_SIZE, b"", 4)?, 4)?
  require_mapping(version, memory, size, page_size, machine == "x86_64")
}
