##! Runs a script of the evaluator on a grading host with that host's pinned
##! runtime. The host is this machine, or the one that XVMM_KVM_HOST names for
##! ssh, or another grading host named by its caller.

use evidence

type Capture = {status: Status, stdout: Str, stderr: Str}

const WORD = rx"^[A-Za-z0-9@%+=:,./_-]*$"

# $1 is the runtime below the home directory, the rest the script and its words.
# The staged trees arrive on standard input.
const PERFORM = r"""
set -eu
umask 077
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH
runtime=$HOME/$1
script=$2
shift 2
[ -x "$runtime" ] || { echo "put the pinned runtime at $(hostname):$runtime" >&2; exit 1; }
stage=$(mktemp -d "$HOME/.cache/xvmm/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
cd "$stage"
tar xf -
XSH_MODULE_PATH=$stage/conformance/lib:$stage/conformance "$runtime" "conformance/$script" -- "$@"
"""

## Where a grading host of one class keeps its pinned runtime, below the home directory.
export proc runtime_for(home: Path, host: Str) -> Result[Str, Error] { Ok(f".cache/xvmm/runtime-{evidence.pin_of(home, host)?.sha256[..16]}/xsh") }

## Where this host keeps the pinned runtime of its own class.
export proc runtime(home: Path) -> Result[Str, Error] { runtime_for(home, evidence.host()?) }

## Runs a script of the evaluator tree home. It finds the sources of the
## candidate tree as candidate/src in its working directory. The output of the
## script is that of this process.
export proc perform(home: Path, tree: Path, script: Str, words: List[Str]) -> Result[Status, Error] {
  for word in words { fail f"unusable argument {word}" unless WORD.matches(word) }
  tempdir stage {
    let _ = fs.copy_tree(home, stage / "conformance")
    (stage / "candidate").mkdir()
    let _ = fs.copy_tree(tree / "src", stage / "candidate/src")
    let archive = stage / "stage.tar"
    env ({COPYFILE_DISABLE: "1"}) { run tar -C $stage --format=ustar -cf $archive conformance candidate }
    # The remote host has its own class, so it uses that class's pinned runtime
    # path rather than the one of the host that started the run.
    let line = if let host = env.get("XVMM_KVM_HOST") ?? null {
      [runtime_for(home, "linux-x86_64")?, script, @words]
    } else { [runtime(home)?, script, @words] }
    let shell = if let host = env.get("XVMM_KVM_HOST") ?? null {
      let quoted = [f"'{word}'" for word in line].join(" ")
      ["ssh", "-o", "BatchMode=yes", host, f"sh -c '{PERFORM.replace("'", with: "'\\''")}' sh {quoted}"]
    } else { ["sh", "-c", PERFORM, "sh", @line] }
    process.run(process.command_argv(shell[0], shell, stdin: archive, accept: range(256) |> collect))?
  }
}

## Runs a script of the evaluator tree home on another grading host over ssh and
## returns what it printed. The staged trees arrive on standard input. host is
## the peer's class, which picks its pinned runtime.
export proc capture_on(peer: Str, host: Str, home: Path, tree: Path, script: Str, words: List[Str]) -> Result[Capture, Error] {
  for word in words { fail f"unusable argument {word}" unless WORD.matches(word) }
  tempdir stage {
    let _ = fs.copy_tree(home, stage / "conformance")
    (stage / "candidate").mkdir()
    let _ = fs.copy_tree(tree / "src", stage / "candidate/src")
    let archive = stage / "stage.tar"
    env ({COPYFILE_DISABLE: "1"}) { run tar -C $stage --format=ustar -cf $archive conformance candidate }
    let line = [runtime_for(home, host)?, script, @words]
    let quoted = [f"'{word}'" for word in line].join(" ")
    let shell = ["ssh", "-o", "BatchMode=yes", peer, f"sh -c '{PERFORM.replace("'", with: "'\\''")}' sh {quoted}"]
    let out = run.capture --text --timeout=600s @shell < $archive
    Capture(status: out.status, stdout: out.stdout, stderr: out.stderr)
  }
}
