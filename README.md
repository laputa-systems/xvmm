# XVMM

XSH-native microVM monitor in development for Laputa and the fleet. Start with a small, independently verified Firecracker-compatible surface (KVM Linux, Apple Silicon HVF), then branchable agent machines and performance hillclimbing. Buildlib, XSH and crabc are first-party foundations. Asterinas is a first-class x86 guest target; Asterinas as a virtualization host is a conditional research direction.

XV1 is open for independently reviewed Linux x86 and provisional host-independent work. [Buildlib tasks](bootstrap/README.md) run trusted single-page KVM and HVF probes and a Firecracker reference check. The monitor boots Linux and Asterinas on x86 KVM with a runtime from an unreleased XSH branch. The monitor, isolation and autonomous campaign remain unqualified. Do not use for untrusted guests.

- [Open work and dependencies](work/tickets/)
- [Campaign design and procedures](docs/roadmap.md)
- [How lanes work, for agents and the coordinator](docs/lanes.md)
- [Architecture and pinned references](docs/architecture.md)
- [Parity contract](docs/parity.md)

Resume prompt: `resume the roadmap`.
