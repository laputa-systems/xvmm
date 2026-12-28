##! Required fields of one Linux task's proc status.

## Every sampled task must report a single nonempty value for the requested field.
export pure value(status: Str, name: Str) -> Str? {
  var found: Str? = null
  for line in status.lines() {
    if line.starts_with(f"{name}:") {
      if found != null { return null }
      let text = line[name.count_chars() + 1..].trim()
      if text.is_empty() { return null }
      found = text
    }
  }
  found
}
