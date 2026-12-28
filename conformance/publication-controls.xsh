use lib.publication

let old = publication.Pair(state: "prior", memory: "before")
assert !publication.replaced(old, old, "after")
assert !publication.replaced(publication.Pair(state: "prior", memory: "after"), old, "after")
assert publication.replaced(publication.Pair(state: "new", memory: "after"), old, "after")
assert publication.whole(null, null, "after", null)
assert publication.whole(null, "after", "after", null)
assert !publication.whole("new", null, "after", null)
assert publication.whole("prior", "before", "after", old)
assert publication.whole("new", "after", "after", old)
assert !publication.whole("prior", "after", "after", old)
assert !publication.whole("new", "before", "after", old)
assert !publication.whole("new", "partial", "after", old)
assert !publication.whole(null, "after", "after", old)
assert !publication.whole(null, null, "after", old)
print "snapshot publication controls passed"
