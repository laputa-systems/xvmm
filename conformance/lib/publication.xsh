##! A new snapshot may publish memory first. Replacement must retain a complete pair.

## Digests of the files being replaced.
export type Pair = {state: Str, memory: Str}

## A successful replacement must retire the old state and publish target RAM.
export pure replaced(current: Pair, previous: Pair, target: Str) -> Bool {
  current.state != previous.state and current.memory == target
}

## A newly serialized state can vary, so the caller also loads each published pair.
export pure whole(state: Str?, memory: Str?, target: Str, previous: Pair?) -> Bool {
  if let old = previous {
    if state == null { return false }
    if state == old.state { return memory == old.memory }
  }
  (state == null and memory == null) or memory == target
}
