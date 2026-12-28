use plan

enum Source: Str { Firecracker = "firecracker", Contract = "contract" }
enum Classification: Str { ReferenceFailure = "reference_failure" }
type Case = {source: Source, transcript: List[Str]}
type Reference = {id: Str, classification: Classification, firecracker: Str, transcript: List[Str]}
type Frozen = {cases: Map[Case]}
type Baseline = {plan: Str, inventory: Str, pytest_x86_64: Str, pytest_fixtures: Str}

let manifest = p"conformance/plan.json"
let inventory = p"conformance/upstream.tsv"
let collection = p"conformance/pytest-x86_64.txt"
let baseline = json.read(p"conformance/baseline.json")?.require_exact(Baseline)?
proc verify_pin(file: Path, expected: Str) {
  fail f"baseline digest mismatch for {file}" unless expected == hash.sha256(file)?.hex()
}

verify_pin(manifest, baseline.plan)
verify_pin(inventory, baseline.inventory)
verify_pin(collection, baseline.pytest_x86_64)
verify_pin(p"conformance/pytest-x86_64.sha256", baseline.pytest_fixtures)
assert verify_pin(inventory, baseline.plan) is Err(_)
let graph = json.read(manifest)?.require_exact(plan.Plan)?
let ids = collect {
  for entry in graph.units {
    for id in entry.value.cases { yield id }
  }
}
plan.validate(graph, ids)
proc validate_row(row: Str, ids: List[Str], seen: Map[Bool]) -> Result[Str] {
  let fields = row.split("\t")
  fail f"malformed inventory row {row}" unless fields.len() == 3 and !fields[0].is_empty() and !fields[2].is_empty()
  fail f"duplicate test {fields[0]}" if fields[0] in seen
  let disposition = fields[1]
  fail f"unknown disposition {row}" unless disposition in ["review", "adapt", "refuse", "replay", "exclude", "defer"]
  if disposition in ["replay", "adapt", "refuse"] {
    for id in fields[2].split(",") { fail f"unknown case {id} in {row}" unless id in ids }
  }
  Ok(disposition)
}

var seen: Map[Bool] = {}
var counts: Map[Int] = {}
for row in inventory.lines()? {
  let disposition = validate_row(row, ids, seen)?
  seen[row.split("\t")[0]] = true
  counts[disposition] = (counts.get(disposition) ?? 0) + 1
}
assert validate_row("broken", ids, {}) is Err(_)
assert validate_row("x\treplay\tmissing", ids, {}) is Err(_)
assert validate_row("x\tunknown\twhy", ids, {}) is Err(_)
assert validate_row("x\texclude\twhy", ids, {x: true}) is Err(_)
print f"Firecracker functions={seen.len()} {json.encode(counts)?}"
proc validate_collection(collection: Path, seen: Map[Bool]) {
  var nodes: Map[Bool] = {}
  var collected: Map[Bool] = {}
  var unavailable = 0
  let DESELECTED = "DESELECTED "
  for line in collection.lines()? {
    let excluded = line.starts_with(DESELECTED)
    let node = if excluded { line[DESELECTED.byte_len()..] } else { line }
    fail f"duplicate pytest node {node}" if node in nodes
    let function = f"tests/{node.split("[")[0].replace("::", with: ":")}"
    fail f"pytest node outside inventory: {node}" unless function in seen
    nodes[node] = true
    collected[function] = true
    if excluded { unavailable += 1 }
  }
  for entry in seen {
    fail f"missing pytest function {entry.key}" unless entry.key in collected
  }
  print f"Firecracker x86_64 nodes={nodes.len()} deselected={unavailable}"
}
validate_collection(collection, seen)
let frozen = json.read(p"conformance/expected.json")?.require(Frozen)?.cases
let reference = json.read(p"conformance/reference-failure.json")?.require_exact(Reference)?
assert reference.id == "L-X86:VQ/malformed" and reference.classification == ReferenceFailure
assert reference.firecracker == "2877ca690fcb45557ec9322bd5cca36a5883d941"
assert reference.transcript[2..4] == ["1d=0000000001020000", "1e=00"]
let refusal = [@reference.transcript[..2], "1d=0000000000000000", "1e=ee", @reference.transcript[4..]]
let written = json.read(p"conformance/contract.json")?.require(Map[List[Str]])?
assert written[reference.id] == refusal
assert frozen[reference.id].source == Contract and frozen[reference.id].transcript == refusal
assert "L-X86:API/refuse-uffd" in graph.units["snapshot"].cases
assert frozen["L-X86:CONSUMER/linux-restore"].transcript != frozen["L-X86:CONSUMER/linux-isolation"].transcript
for profile in ["L-X86", "L-ARM", "M-ARM", "U"] {
  let required = [id for id in ids if id.starts_with(f"{profile}:")]
  print f"{profile} required={required.len()} frozen={[id for id in required if id in frozen].len()}"
}
print "dev/lanes.xsh status tells what counts."
