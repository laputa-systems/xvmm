use lib.task_status

assert task_status.value("Seccomp_filters:\t1\nSeccomp:\t2\n", "Seccomp") == "2"
assert task_status.value("Seccomp_filters:\t1\n", "Seccomp") == null
assert task_status.value("Seccomp:\t\n", "Seccomp") == null
assert task_status.value("Seccomp:\t2\nSeccomp:\t2\n", "Seccomp") == null
assert task_status.value("Seccomp:\t0\n", "Seccomp") == "0"
print "per-thread status controls passed"
