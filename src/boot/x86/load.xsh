##! Puts a kernel, its command line and its initial disk into guest RAM.

use boot.x86.image
use boot.x86.processor
use boot.x86.tables
use contracts.errors
use contracts.layout
use contracts.machine
use contracts.wire
use host.files
use memory.guest

const COPY = 4194304

## Where the first processor starts, and how.
export type Start = {entry: processor.Entry, instruction: Int}

proc copy(file: FsFile, ram: guest.Memory, address: Int, size: Int) {
  var done = 0
  while done < size {
    let part = file.read_at(done, wire.least(size - done, COPY))?
    return Err(errors.VmmError.Invalid("the initial disk shrank while loading")) if part.is_empty()
    guest.write(ram, address + done, part)
    done += part.len()
  }
}

proc load_disk(path: Path, ram: guest.Memory, kernel: image.Image) -> Result[tables.Disk] {
  let file = files.open(path)?
  defer file.close()?
  let length = file.size()?
  let address = tables.disk_address(ram, kernel, length)?
  copy(file, ram, address, length)
  Ok(tables.Disk(address:, length:))
}

## Loads the boot source of a machine; arguments is the complete kernel command line.
export proc load(ram: guest.Memory, description: machine.Machine, arguments: Str) -> Result[Start, Error] {
  guard let source = description.boot else { return Err(errors.VmmError.State("the boot source is missing")) }
  let line = bytes.from_text(arguments)
  return Err(errors.VmmError.Invalid("the kernel command line is too long")) if line.len() >= layout.COMMAND_LINE_MAX
  let kernel = files.open(source.kernel)?
  defer kernel.close()?
  let loaded = image.load(kernel, ram)?
  let disk = if let path = source.initrd { load_disk(path, ram, loaded)? } else { null }
  guest.write(ram, layout.COMMAND_LINE, bytes.concat([line, bytes.zero(1)?]))
  tables.write_acpi(ram, description.vcpus, description.pci)
  let start = if let address = loaded.pvh_entry {
    Start(entry: processor.Pvh(tables.write_pvh(ram, disk)?), instruction: address)
  } else {
    Start(entry: processor.Linux(tables.write_linux(ram, disk, line.len() + 1, loaded.setup)?), instruction: loaded.entry)
  }
  processor.write_tables(ram, start.entry)
  Ok(start)
}
