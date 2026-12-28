##! Opens files that a request, a configuration or a saved state names.

use contracts.errors

## Resolves a link once. The runtime opens nonblocking without following a
## replacement link and checks the descriptor for a regular file.
export proc open(path: Path, writable = false) -> Result[FsFile, Error] {
  let place = path.resolve()?
  return Err(errors.VmmError.Invalid("expected a regular file")) unless fs.stat(place)?.kind == "file"
  fs.open_file(place, writable:)
}
