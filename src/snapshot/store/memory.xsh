##! Guest RAM on disk: full and differential files, and private restores.

use contracts.errors
use memory.guest

## Writes RAM to a new file that appears complete or not at all.
export proc write_full(_ram: guest.Memory, _path: Path) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Writes the pages with the given numbers into an existing or sparse file.
export proc write_differential(_ram: guest.Memory, _path: Path, _pages: List[Int]) -> Result[Unit, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## RAM holding a private copy of a file: guest writes never reach the file.
export proc restore(_dir: Path, _path: Path, _size: Int) -> Result[guest.Memory, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}
