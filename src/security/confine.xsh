##! Gives up every privilege the monitor does not need once its files are open.

use contracts.errors

## What the machine legitimately needs after start.
export type Grant = {api: Bool, network: Bool, vsock: Bool, snapshots: Bool}

type Instruction = {code: Int, yes: Int = 0, no: Int = 0, value: Int = 0}

const KILL = 2147483648
const ALLOW = 2147418112

pure instruction(code: Int, value: Int = 0, yes: Int = 0, no: Int = 0) -> Instruction {
  Instruction(code:, value:, yes:, no:)
}

pure allowed(values: List[Int]) -> List[Instruction] {
  collect { for n in values { yield instruction(21, value: n, no: 1); yield instruction(6, value: ALLOW) } }
}

pure guarded(number: Int, body: List[Instruction]) -> List[Instruction] {
  [instruction(21, value: number, no: body.len()), @body]
}

pure equal_word(offset: Int, value: Int) -> List[Instruction] {
  [instruction(32, value: offset), instruction(21, value:, yes: 1), instruction(6, value: KILL)]
}

## The classic BPF program that allows the system calls of a grant and kills the
## process on any other. Only the monitor's own thread group may be signaled; the
## filesystem reach is jailed by jail.xsh, so calls like openat are not path-filtered.
export pure filter(grant: Grant, thread_group: Int) -> Result[Bytes, Error] {
  return Err(errors.VmmError.Invalid("thread group")) if thread_group <= 0 or thread_group > 2147483647
  let c = linux.net_constants()
  # 0xffffffff is the syscall number strace fault injection uses to suppress an
  # injected call (strace replaces the call with an invalid number and returns the
  # injected result itself); the kernel returns ENOSYS for it otherwise.
  let calls = [0, 1, 2, 3, 4, 5, 6, 7, 8, 11, 12, 13, 14, 15, 17, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28,
    32, 33, 35, 39, 44, 45, 60, 72, 74, 75, 77, 79, 87, 89, 91, 96, 97, 98, 102, 104, 107, 108, 110,
    125, 131, 186, 202, 204, 228, 231, 232, 233, 257, 262, 267, 270, 271, 273, 290, 291, 292, 302, 318, 328, 332, 334, 4294967295]
  let snapshot_calls = if grant.snapshots { [73, 82, 83, 84, 85, 86, 138, 217, 259, 263, 264, 265, 316, 437] } else { [] }
  let socket_calls = if grant.api or grant.vsock { [42, 43, 46, 47, 48, 49, 50, 51, 52, 54, 55, 288] } else { [] }
  # 1075883590, 1074835010 and 44672 are KVM_SET_USER_MEMORY_REGION, KVM_GET_DIRTY_LOG and
  # KVM_RUN, which net_constants() does not name; 21523 is TIOCGWINSZ, which the runtime
  # asks on stdout for its output width.
  let ioctls = [c.KVM_GET_API_VERSION, c.KVM_CHECK_EXTENSION, c.KVM_GET_VCPU_MMAP_SIZE, c.KVM_CREATE_VM, c.KVM_SET_TSS_ADDR,
    c.KVM_CREATE_IRQCHIP, c.KVM_CREATE_PIT2, c.KVM_CREATE_VCPU, c.KVM_IRQ_LINE, c.KVM_SIGNAL_MSI, c.KVM_GET_SUPPORTED_CPUID,
    c.KVM_SET_CPUID2, c.KVM_SET_MSRS, c.KVM_GET_REGS, c.KVM_SET_REGS, c.KVM_GET_SREGS, c.KVM_SET_SREGS, c.KVM_SET_FPU,
    c.KVM_GET_FPU, c.KVM_GET_LAPIC, c.KVM_SET_LAPIC, c.KVM_GET_CLOCK, c.KVM_SET_CLOCK, c.KVM_GET_IRQCHIP, c.KVM_SET_IRQCHIP,
    c.KVM_GET_PIT2, c.KVM_SET_PIT2, c.KVM_GET_MP_STATE, c.KVM_SET_MP_STATE, c.KVM_GET_VCPU_EVENTS, c.KVM_SET_VCPU_EVENTS,
    c.KVM_GET_MSRS, c.KVM_GET_CPUID2, c.KVM_GET_DEBUGREGS, c.KVM_SET_DEBUGREGS, c.KVM_GET_XSAVE, c.KVM_SET_XSAVE,
    c.KVM_GET_XCRS, c.KVM_SET_XCRS, c.KVM_IOEVENTFD, c.KVM_IRQFD, c.KVM_SET_GSI_ROUTING, c.KVM_GET_MSR_INDEX_LIST,
    c.KVM_GET_TSC_KHZ, c.KVM_SET_TSC_KHZ, 1075883590, 1074835010, 44672, 21523]
  let network_ioctls = if grant.network { [c.TUNSETIFF, c.TUNSETOFFLOAD, c.TUNSETVNETHDRSZ, c.SIOCGIFINDEX] } else { [] }
  let ioctl_body = [instruction(32, value: 24), @allowed([@ioctls, @network_ioctls]), instruction(6, value: KILL)]
  let unix_socket = [@equal_word(20, 0), @equal_word(16, 1), instruction(6, value: ALLOW)]
  # The runtime adds SOCK_CLOEXEC and SOCK_NONBLOCK to the type; the base type must be SOCK_DGRAM.
  let inet_type = [instruction(32, value: 24), instruction(84, value: 255), instruction(21, value: 2, yes: 1), instruction(6, value: KILL)]
  let inet_dgram = [@equal_word(20, 0), @equal_word(16, 2), @inet_type, @equal_word(32, 0), instruction(6, value: ALLOW)]
  # socket(domain, type, protocol): AF_UNIX when api or vsock is granted; AF_INET SOCK_DGRAM for the tap query when network is granted.
  let socket_body = if grant.api or grant.vsock {
    if grant.network { [instruction(32, value: 16), instruction(21, value: 1, yes: 0, no: unix_socket.len()), @unix_socket, @inet_dgram] } else { unix_socket }
  } else if grant.network { inet_dgram } else { [] }
  let clone_body = [@equal_word(20, 0), @equal_word(16, 8195840), instruction(6, value: ALLOW)]
  let signal_body = [@equal_word(20, 0), @equal_word(16, thread_group), instruction(6, value: ALLOW)]
  let compare_body = [@equal_word(16, thread_group), @equal_word(24, thread_group), @equal_word(32, 0), instruction(6, value: ALLOW)]
  # prctl options the monitor uses: PR_SET_PDEATHSIG, PR_GET_PDEATHSIG, PR_SET_NAME, PR_GET_NAME,
  # PR_CAPBSET_READ, PR_GET_SECUREBITS, PR_GET_NO_NEW_PRIVS and PR_CAP_AMBIENT.
  let prctl_body = [@equal_word(20, 0), instruction(32, value: 16), @allowed([1, 2, 15, 16, 23, 27, 39, 47]), instruction(6, value: KILL)]
  let memory_body = [instruction(32, value: 32), instruction(69, value: 4, no: 1), instruction(6, value: KILL), instruction(6, value: ALLOW)]
  let program = [instruction(32, value: 4), instruction(21, value: 3221225534, yes: 1), instruction(6, value: KILL),
    instruction(32), @guarded(16, ioctl_body), @(if grant.api or grant.vsock or grant.network { guarded(41, socket_body) } else { [] }),
    @(if grant.api or grant.vsock { guarded(53, unix_socket) } else { [] }), @guarded(312, compare_body),
    @guarded(56, clone_body), @guarded(157, prctl_body), @guarded(234, signal_body), @guarded(9, memory_body), @guarded(10, memory_body),
    @allowed([@calls, @snapshot_calls, @socket_calls]), instruction(6, value: KILL)]
  Ok(bytes.concat([bytes.concat([bytes.pack_le(i.code, 2)?, bytes.pack_le(i.yes, 1)?, bytes.pack_le(i.no, 1)?, bytes.pack_le(i.value, 4)?]) for i in program]))
}

## Applies no_new_privs and installs the filter on every thread. Pass
## process.current_pid() to filter at installation. There is no way back.
export proc enter(grant: Grant) -> Result[Unit, Error] {
  let program = filter(grant, process.current_pid()?)?
  linux.set_no_new_privs()
  linux.set_seccomp_filter(program)
}
