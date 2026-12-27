##! Creates and loads snapshots of a stopped board.

use api.routes
use contracts.errors
use lifecycle.board

## Writes both files. The board stays paused and unchanged.
export proc create(_paused: board.Board, _files: routes.SnapshotFiles) -> Result[board.Board, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}

## Builds a paused board from both files.
export proc load(_files: routes.LoadFiles) -> Result[board.Board, Error] {
  Err(errors.VmmError.Unsupported("snapshots"))
}
