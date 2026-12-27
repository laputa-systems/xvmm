use plan

type Baseline = {plan: Str, inventory: Str, native: List[Str]}

let manifest = p"conformance/plan.json"
let inventory = p"conformance/upstream.tsv"
let baseline = json.read(p"conformance/baseline.json")?.require_exact(Baseline)?
exit 1 unless baseline.plan == hash.sha256(manifest)?.hex() and baseline.inventory == hash.sha256(inventory)?.hex()
let graph = json.read(manifest)?.require_exact(plan.Plan)?
let ids = collect {
  for entry in graph.units {
    for id in entry.value.cases { yield id }
  }
}
plan.validate(graph, ids)
var seen: Map[Bool] = {}
var counts: Map[Int] = {}
for row in inventory.lines()? {
  let fields = row.split("\t")
  exit 1 unless fields.len() == 3 and fields[0] not in seen and !fields[2].is_empty()
  let disposition = fields[1]
  exit 1 unless disposition in ["review", "adapt", "refuse", "replay", "exclude", "defer"]
  if disposition in ["replay", "adapt", "refuse"] {
    for id in fields[2].split(",") { exit 1 unless id in ids }
  }
  seen[fields[0]] = true
  counts[disposition] = (counts.get(disposition) ?? 0) + 1
}
print f"Firecracker functions={seen.len()} {json.encode(counts)?}"
exit 1 unless baseline.native.is_empty()
for profile in ["L-X86", "L-ARM", "M-ARM", "U"] {
  let required = [id for id in ids if id.starts_with(f"{profile}:")]
  print f"{profile} native=0 required={required.len()}"
}
print "XV0 blocked. No worker claims. Next XV0.2 runtime and XV0.3 oracle evidence."
