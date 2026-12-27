##! Confines itself as the monitor does and then tries something:
##! confined.xsh -- ACTION. The process must not survive an action it may not do.

use security.confine

const INTERNET = 2
const PACKET = 17
const STREAM = 1
const RAW = 3

let runtime = applet.current_exe()?
confine.enter(confine.Grant(api: true, network: true, vsock: true, snapshots: true))?
match args[0] {
  "nothing" => {}
  "file" => fp"allowed".write("written")
  "program" => {
    let _ = process.run(process.command_argv(runtime.display(), ["runtime", "/units/mark.xsh"]))
  }
  "internet socket" => { let _ = linux.socket(INTERNET, STREAM) }
  "packet socket" => { let _ = linux.socket(PACKET, RAW) }
  "mount" => { let _ = linux.mount(b"none", p"/proc", "tmpfs") }
  "root directory" => { let _ = linux.chroot(p"/work") }
  "signal to another process" => { let _ = process.kill(1, "TERM") }
  else => { exit 2 }
}
print "survived"
