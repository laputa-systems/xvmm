##! The system call filter as the kernel would run it.

use security.confine

const X86_64 = 3221225534
const OTHERS = [{name: "i386", number: 1073741827}, {name: "arm64", number: 3221225655}]
const X32 = 1073741824
const ALLOW = 2147418112
const KILL = 2147483648
const WORD = 4294967296
const LAST = 600

type Instruction = {code: Int, yes: Int, no: Int, value: Int}

type Call = {number: Int, first: Int = 0, second: Int = 0, third: Int = 0}

type Named = {name: Str, call: Call}

let everything = confine.Grant(api: true, network: true, vsock: true, snapshots: true)
let nothing = confine.Grant(api: false, network: false, vsock: false, snapshots: false)

pure parsed(program: Bytes) -> Result[List[Instruction]] {
  fail "the filter is no list of instructions" if program.len() % 8 != 0 or program.is_empty() or program.len() > 4096 * 8
  let all = [Instruction(
    code: bytes.unpack_le(program, 2, offset: at * 8)?, yes: bytes.unpack_le(program, 1, offset: at * 8 + 2)?,
    no: bytes.unpack_le(program, 1, offset: at * 8 + 3)?, value: bytes.unpack_le(program, 4, offset: at * 8 + 4)?,
  ) for at in range(program.len() / 8)]
  Ok(all)
}

# struct seccomp_data, as 32-bit words.
pure words(call: Call, architecture: Int) -> List[Int] {
  [
    call.number, architecture, 0, 0, call.first % WORD, call.first / WORD, call.second % WORD, call.second / WORD, call.third % WORD, call.third / WORD,
    0, 0, 0, 0, 0, 0,
  ]
}

pure verdict(program: List[Instruction], call: Call, architecture = X86_64) -> Result[Str] {
  let data = words(call, architecture)
  var memory = [0 for _ in range(16)]
  var a = 0
  var x = 0
  var at = 0
  for _ in range(program.len()) {
    fail "the filter ends without an answer" if at >= program.len()
    let step = program[at]
    at += 1
    let operand = if step.code / 8 % 2 == 1 { x } else { step.value }
    match step.code {
      32 => {
        fail f"the filter reads offset {step.value}" if step.value % 4 != 0 or step.value / 4 >= data.len()
        a = data[step.value / 4]
      }
      0 => { a = step.value }
      1 => { x = step.value }
      2 => { memory[step.value] = a }
      3 => { memory[step.value] = x }
      96 => { a = memory[step.value] }
      97 => { x = memory[step.value] }
      7 => { x = a }
      135 => { a = x }
      4 | 12 => { a = (a + operand) % WORD }
      20 | 28 => { a = (a + WORD - operand) % WORD }
      84 | 92 => { a = a.bit_and(operand) }
      68 | 76 => { a = a.bit_or(operand) }
      5 => { at += step.value }
      21 | 29 => { at += if a == operand { step.yes } else { step.no } }
      37 | 45 => { at += if a > operand { step.yes } else { step.no } }
      53 | 61 => { at += if a >= operand { step.yes } else { step.no } }
      69 | 77 => { at += if a.bit_and(operand) != 0 { step.yes } else { step.no } }
      6 | 22 => {
        let answer = if step.code == 22 { a } else { step.value }
        return Ok(if answer == ALLOW { "allowed" } else if answer == KILL { "killed" } else { f"answered {answer}" })
      }
      else => { fail f"the filter has the instruction {step.code}" }
    }
  }
  fail "the filter does not end"
}

let group = process.current_pid()?
let full = parsed(confine.filter(everything, group)?)?
let least = parsed(confine.filter(nothing, group)?)?
for program in [full, least] {
  for signal in range(65) {
    assert verdict(program, Call(number: 234, first: group + 1, second: group + 1, third: signal))? == "killed"
  }
}

# The names of calls that do not get the expected verdict.
pure others(program: List[Instruction], calls: List[Named], expected: Str) -> Result[Str] {
  let names = collect { for {name, call} in calls { if verdict(program, call)? != expected { yield name } } }
  Ok(if names.is_empty() { "all" } else { f"all but {names.join(" ")}" })
}

let needed = [
  Named(name: "write", call: Call(number: 1, first: 1)), Named(name: "futex", call: Call(number: 202)), Named(name: "exit_group", call: Call(number: 231)),
  Named(name: "KVM_RUN", call: Call(number: 16, first: 5, second: 44672)),
]
let forbidden = [Named(name:, call: Call(number:)) for {name, number} in [
  {name: "fork", number: 57}, {name: "vfork", number: 58}, {name: "execve", number: 59}, {name: "execveat", number: 322}, {name: "kill", number: 62},
  {name: "ptrace", number: 101}, {name: "process_vm_readv", number: 310}, {name: "process_vm_writev", number: 311}, {name: "mount", number: 165},
  {name: "umount2", number: 166}, {name: "pivot_root", number: 155}, {name: "chroot", number: 161}, {name: "setns", number: 308}, {name: "unshare", number: 272},
  {name: "bpf", number: 321}, {name: "add_key", number: 248}, {name: "request_key", number: 249}, {name: "keyctl", number: 250}, {name: "init_module", number: 175},
  {name: "delete_module", number: 176}, {name: "finit_module", number: 313}, {name: "kexec_load", number: 246}, {name: "reboot", number: 169},
  {name: "setuid", number: 105}, {name: "setgid", number: 106}, {name: "setresuid", number: 117}, {name: "capset", number: 126}, {name: "personality", number: 135},
  {name: "userfaultfd", number: 323}, {name: "perf_event_open", number: 298}, {name: "open_by_handle_at", number: 304}, {name: "swapon", number: 167},
  {name: "iopl", number: 172}, {name: "ioperm", number: 173}, {name: "settimeofday", number: 164}, {name: "clock_settime", number: 227}, {name: "sethostname", number: 170},
  {name: "io_uring_setup", number: 425}, {name: "move_mount", number: 429}, {name: "fsopen", number: 430}, {name: "clone3", number: 435}, {name: "mount_setattr", number: 442},
]]
let arguments = [
  Named(name: "clone as fork", call: Call(number: 56, first: 17)), Named(name: "clone into a user namespace", call: Call(number: 56, first: 268435456)),
  Named(name: "TIOCSTI", call: Call(number: 16, second: 21522)), Named(name: "internet socket", call: Call(number: 41, first: 2, second: 1)),
  Named(name: "internet 6 socket", call: Call(number: 41, first: 10, second: 1)), Named(name: "netlink socket", call: Call(number: 41, first: 16, second: 3)),
  Named(name: "packet socket", call: Call(number: 41, first: 17, second: 3)), Named(name: "family above 32 bits", call: Call(number: 41, first: WORD + 1, second: 1)),
]
let granted = [Named(name: "a Unix socket", call: Call(number: 41, first: 1, second: 1)), Named(name: "TUNSETIFF", call: Call(number: 16, first: 5, second: 1074025674))]

for {name, program} in [{name: "full grant", program: full}, {name: "no grant", program: least}] {
  print f"{name} allows what every machine needs: {others(program, needed, "allowed")?}"
  print f"{name} kills forbidden calls: {others(program, forbidden, "killed")?}"
  print f"{name} kills forbidden arguments: {others(program, arguments, "killed")?}"
  # 0xffffffff is the syscall number strace fault injection substitutes to suppress an
  # injected call (the kernel returns ENOSYS for it), so the crash matrix needs a
  # filter to allow it; every other number outside the architecture is still unknown.
  let unknown = [Named(name: f"{number}", call: Call(number:)) for number in [@[number for number in range(470, LAST)], 1000, 65536, 2147483647]]
  print f"{name} kills unknown calls: {others(program, unknown, "killed")?}"
  let foreign = [Named(name: f"{number}", call: Call(number: X32 + number)) for number in range(LAST)]
  print f"{name} kills x32 calls: {others(program, foreign, "killed")?}"
  for {name: architecture, number: code} in OTHERS {
    let alive = [number for number in range(LAST) if verdict(program, Call(number:), architecture: code)? != "killed"]
    print f"{name} kills {architecture} calls: {alive.is_empty()}"
  }
}
print f"full grant allows devices: {others(full, granted, "allowed")?}"
print f"no grant kills devices: {others(least, granted, "killed")?}"
