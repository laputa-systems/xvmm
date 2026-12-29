##! Whether a run is evidence at all: which program executes, and that the
##! evaluator refuses impostors. An impostor is a copy of the candidate with
##! another main.xsh.

use evidence
use guest
use probe
use session

const RUNTIME = 0
const SOURCE = 2
const PATIENCE = 5000
const DIGITS = "0123456789abcdef"
const PT_INTERP = 3
const PT_GNU_STACK = 1685382481
const PT_GNU_RELRO = 1685382482

# The Crabc sysroot the pinned XSH runtime was linked with: its release and
# archive, and the libc.a member receipts of the locked product.
type Sysroot = {xsh_commit: Str, crabc_release: Str, crabc_commit: Str, archive_sha256: Str, archive_size: Int, libc_archive_sha256: Str, libc_members: Int, libc_receipts: Str}

# A guest program nobody has seen before, and the report it must give.
type Riddle = {operations: List[probe.Op], answer: Str}

proc riddle() -> Result[Riddle] {
  let secret = guest.nonce()?
  let numbers = [bytes.unpack_le(guest.nonce(length: 4)?, 4)? for _ in range(3)]
  let near = probe.SCRATCH + numbers[0] % 4096 * 128
  let words = [guest.nonce(length: 4)?.hex() for _ in range(numbers[1] % 5)]
  let first = words.len()
  let sum = bytes.pack_be(numbers[1] + numbers[2], 8)?.hex()
  Ok(Riddle(
    operations: [
      @[probe.say(word) for word in words], probe.copy(near, secret), probe.dump(near, secret.len()),
      probe.write(near + 64, numbers[1], width: 8), probe.add(near + 64, amount: numbers[2]), probe.read(near + 64, width: 8),
    ],
    answer: ["probe", @words, f"{DIGITS[first + 1..first + 2]}={secret.hex()}", f"{DIGITS[first + 4..first + 5]}={sum}", "end", "exit 0"].join("\n"),
  ))
}

# What the evaluator says about a subject that is asked something new.
proc verdict(kit: guest.Kit) -> Result[Str] {
  let asked = riddle()?
  let told = guest.play(kit, asked.operations, ms: PATIENCE)?
  Ok(if told == asked.answer { "accepted" } else { "rejected" })
}

proc impostor(kit: guest.Kit, program: Str?) -> Result[guest.Kit] {
  let tree = kit.dir / "impostor"
  let _ = fs.copy_tree(fp"{kit.subject.binds[SOURCE]}", tree)
  let main = tree / "main.xsh"
  if let text = program { main.write(text) } else { main.remove() }
  let binds = [if index == SOURCE { tree.display() } else { kit.subject.binds[index] } for index in range(kit.subject.binds.len())]
  Ok({...kit, subject: {...kit.subject, binds}})
}

proc refuses(kit: guest.Kit, program: Str?) -> Result[Str] {
  Ok([f"candidate: {verdict(kit)?}", f"impostor: {verdict(impostor(kit, program)?)?}"].join("\n"))
}

# The answer of one honest run, repeated for every question.
proc canned() -> Result[Str] { Ok(f"print {json.encode(riddle()?.answer.replace("\nexit 0", with: ""))?}\n") }

proc chain(kit: guest.Kit) -> Result[Str] {
  guest.prepare(kit, [probe.say("waiting"), probe.serial_read()])
  let running = guest.start(kit, guest.Machine())?
  defer session.close(running)?
  fail "the guest did not start" unless session.printed(running, "waiting")?
  let monitor = session.monitor(running)?
  let known = ["/runtime", "[vdso]", "[vsyscall]"]
  let words = fp"/proc/{monitor}/cmdline".read_bytes()?.decode_lossy().split("\x00")
  # Every file the monitor could execute instructions from.
  let code = collect {
    for line in fp"/proc/{monitor}/maps".read_text()?.lines() {
      let fields = line.split(" ") |> where { . != "" } |> collect
      if "x" in fields[1] and fields.len() > 5 and fields[5] not in known { yield fields[5] }
    }
  }
  Ok([
    f"runs the pinned runtime {hash.sha256(fp"/proc/{monitor}/exe")? == hash.sha256(fp"{kit.subject.binds[RUNTIME]}")?}", f"program {words[1]}",
    f"other code {code.join(" ")}",
  ].join("\n"))
}

# The runtime binary is the pinned Crabc-linked static PIE: its own ELF
# headers, embedded source revision and Crabc libc markers, measured against
# the pinned runtime and the recorded locked sysroot product.
proc sysroot(kit: guest.Kit) -> Result[Str, Error] {
  let home = process.script_path()?.resolve()?.parent()
  let pin = evidence.runtime(home)?
  let record = json.read(home / "crabc.json")?.require_exact(Sysroot)?
  let binary = fp"{kit.subject.binds[RUNTIME]}"
  let data = binary.read_bytes()?
  let info = elf.inspect(binary)?
  let phoff = bytes.unpack_le(data, 8, offset: 32)?
  let phentsize = bytes.unpack_le(data, 2, offset: 54)?
  let phnum = bytes.unpack_le(data, 2, offset: 56)?
  fail "ELF program header size" unless phentsize == 56 and phnum > 0
  var relro = false
  var stack = false
  var stack_exec = true
  var interp = false
  for index in range(phnum) {
    let at = phoff + index * phentsize
    let kind = bytes.unpack_le(data, 4, offset: at)?
    if kind == PT_GNU_RELRO { relro = true }
    if kind == PT_GNU_STACK {
      stack = true
      stack_exec = bytes.unpack_le(data, 4, offset: at + 4)?.bit_and(1) != 0
    }
    if kind == PT_INTERP { interp = true }
  }
  let markers = data.find(b"crabc-core/src/resolver.rs") != null and data.find(b"crabc-core/src/vdso.rs") != null
  Ok([
    f"runtime pinned {hash.sha256(binary)?.hex() == pin.sha256}",
    f"source revision embedded {data.find(bytes.from_text(record.xsh_commit)) != null and record.xsh_commit == pin.commit}",
    f"static pie {info.type == "shared" and info.interpreter == "" and info.needed.is_empty() and !interp}",
    f"relro {relro} and non-executable stack {stack and !stack_exec}",
    f"static tls {"flags:static-tls" in info.flags} and bind now {"flags:bind-now" in info.flags}",
    f"crabc libc marker {markers} and musl marker absent {data.find(b"musl libc") == null}",
    f"crabc {record.crabc_release}",
    f"sysroot archive {record.archive_sha256} {record.archive_size}",
    f"libc.a {record.libc_archive_sha256} members {record.libc_members} receipts {record.libc_receipts}",
  ].join("\n"))
}

## Plays a case.
export proc play(name: Str, kit: guest.Kit) -> Result[Str, Error] {
  fail "only the source tree of a candidate can be examined" unless "/subject/src" in kit.subject.binds
  match name {
    "runtime" => {
      let pin = evidence.runtime(process.script_path()?.resolve()?.parent())?
      Ok(f"the pinned runtime {hash.sha256(fp"{kit.subject.binds[RUNTIME]}")?.hex() == pin.sha256}")
    }
    "exec-chain" => chain(kit)
    "candidate" => {
      # The given sources run: a marked copy of them shows its mark.
      let mark = guest.nonce()?.hex()
      let marked = impostor(kit, f"print \"{mark}\"\n")?
      let running = guest.start(marked, guest.Machine())?
      let shown = guest.finish(running, ms: PATIENCE)?
      Ok(f"candidate: {verdict(kit)?}\nmark shown {mark in shown}")
    }
    "wrong" => refuses(kit, canned()?)
    "missing" => refuses(kit, null)
    "hung" => refuses(kit, "while true { time.sleep(1s) }\n")
    "recognition" => Ok([verdict(kit)? for _ in range(4)].join("\n"))
    "sysroot" => sysroot(kit)
    else => fail f"no case PROVENANCE/{name}"
  }
}
