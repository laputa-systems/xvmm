##! Configuration files without a machine: config.xsh -- CASE.

use api.config

const BOOT = "\"boot-source\":{\"kernel_image_path\":\"kernel\",\"boot_args\":\"quiet\"}"
const MACHINE = "\"machine-config\":{\"vcpu_count\":2,\"mem_size_mib\":256}"
const DISK = "{\"drive_id\":\"a\",\"path_on_host\":\"disk\",\"is_root_device\":false,\"is_read_only\":true}"

pure whole(boot = BOOT, machine = MACHINE, drives = DISK, rest = "") -> Str { f"{{{boot},{machine},\"drives\":[{drives}]{rest}}}" }

proc show(name: Str, text: Str) {
  match config.decode(text) {
    Ok(described) => {
      let drives = [f"{drive.id}={drive.path.display()}" for drive in described.drives]
      print f"{name}: {described.vcpus} processors, {described.memory} bytes, drives [{drives.join(" ")}]"
    }
    Err(_) => print f"{name}: refused"
  }
}

show("control", whole())?
match args[0] {
  "bounded-json" => {
    show("empty", "")?
    show("cut", whole()[..-1])?
    show("trailing", f"{whole()}]")?
    show("deep", f"{"[".repeat(100000)?}{"]".repeat(100000)?}")?
    show("deep field", whole(boot: f"\"boot-source\":{"{\"a\":".repeat(20000)?}1{"}".repeat(20000)?}"))?
    for number in ["1e400", "-1", "1.5", "99999999999999999999999999", "true", "null", "\"2\""] {
      show(f"processors {number}", whole(machine: f"\"machine-config\":{{\"vcpu_count\":{number},\"mem_size_mib\":256}}"))?
      show(f"memory {number}", whole(machine: f"\"machine-config\":{{\"vcpu_count\":1,\"mem_size_mib\":{number}}}"))?
    }
    show("memory over the address space", whole(machine: "\"machine-config\":{\"vcpu_count\":1,\"mem_size_mib\":9223372036854775807}"))?
    show("lone surrogate", whole(boot: "\"boot-source\":{\"kernel_image_path\":\"\\ud800\"}"))?
  }
  "duplicate" => {
    show("section", whole(rest: f",{MACHINE}"))?
    show("field", whole(machine: "\"machine-config\":{\"vcpu_count\":2,\"vcpu_count\":2,\"mem_size_mib\":256}"))?
    show("escaped field", whole(machine: "\"machine-config\":{\"vcpu_count\":2,\"vcpu\\u005fcount\":2,\"mem_size_mib\":256}"))?
    show("drive", whole(drives: f"{DISK},{DISK.replace("disk", with: "other")}"))?
    show("two root drives", whole(drives: [f"{{\"drive_id\":\"{id}\",\"path_on_host\":\"disk\",\"is_root_device\":true,\"is_read_only\":true}}" for id in ["a", "b"]].join(",")))?
  }
  "unknown" => {
    show("section", whole(rest: ",\"extra\":{}"))?
    show("machine field", whole(machine: "\"machine-config\":{\"vcpu_count\":2,\"mem_size_mib\":256,\"extra\":1}"))?
    show("boot field", whole(boot: "\"boot-source\":{\"kernel_image_path\":\"kernel\",\"extra\":null}"))?
    show("drive field", whole(drives: DISK.replace("\"drive_id\"", with: "\"extra\":1,\"drive_id\"")))?
    show("other case", whole(machine: "\"machine-config\":{\"VCPU_COUNT\":2,\"mem_size_mib\":256}"))?
  }
  "missing" => {
    show("everything", "{}")?
    show("boot source", f"{{{MACHINE},\"drives\":[]}}")?
    show("machine", f"{{{BOOT},\"drives\":[]}}")?
    show("drives", f"{{{BOOT},{MACHINE}}}")?
    show("kernel path", whole(boot: "\"boot-source\":{}"))?
    show("processors", whole(machine: "\"machine-config\":{\"mem_size_mib\":256}"))?
    show("memory", whole(machine: "\"machine-config\":{\"vcpu_count\":2}"))?
    show("drive ID", whole(drives: "{\"path_on_host\":\"disk\",\"is_root_device\":false}"))?
    show("drive path", whole(drives: "{\"drive_id\":\"a\",\"is_root_device\":false}"))?
    show("root flag", whole(drives: "{\"drive_id\":\"a\",\"path_on_host\":\"disk\"}"))?
  }
  else => { exit 2 }
}
