##! Names outcomes in the words of the module contracts.

use contracts.errors

## The kind of a failure.
export pure fault(problem: Error) -> Str {
  match problem {
    errors.VmmError.Unsupported {..} => "unsupported"
    errors.VmmError.Invalid {..} => "invalid"
    errors.VmmError.State {..} => "wrong state"
    errors.VmmError.Guest {..} => "guest fault"
    errors.VmmError.Host {..} => "host fault"
    else => "error"
  }
}

## Whether something was done, or the kind of its failure.
export pure done(result: Result[Unit, Error]) -> Str { match result { Ok(_) => "done", Err(problem) => fault(problem) } }

## A number, or the kind of its failure.
export pure number(result: Result[Int, Error]) -> Str { match result { Ok(value) => f"{value}", Err(problem) => fault(problem) } }

## Whether the bytes are the expected ones, or the kind of the failure.
export pure bytes_as(result: Result[Bytes, Error], expected: Bytes) -> Str {
  match result {
    Ok(value) => if value == expected { "as expected" } else { f"{value.len()} other bytes" }
    Err(problem) => fault(problem)
  }
}
