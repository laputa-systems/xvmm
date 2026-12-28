##! Opens files that a request, a configuration or a saved state names.

use contracts.errors

## Opens an existing file for reading, or also for writing. A block device
## passes only where the caller says so. Anything else is Invalid, also a FIFO,
## which would keep the monitor waiting, and a file it may not open.
export proc open(path: Path, writable = false, device = false) -> Result[FsFile, Error] {
  match opened(path, writable, device) {
    Ok(file) => Ok(file)
    Err(problem) => Err(errors.VmmError.Invalid(f"{path.display()}: {problem.message}"))
  }
}

proc opened(path: Path, writable: Bool, device: Bool) -> Result[FsFile] {
  let place = path.resolve()?
  let kind = fs.stat(place)?.kind
  fail f"a monitor cannot use a {kind}" unless kind == "file" or (device and kind == "block")
  fs.open_file(place, writable:)
}
