# XVMM developer instructions

Read [docs/roadmap.md](docs/roadmap.md) first. It is the sole plan and handoff; "resume the roadmap" means continue from Status, including any checkpoint or environment stop. [Architecture](docs/architecture.md) and [parity contract](docs/parity.md) are normative companions, not competing plans.

Use the pinned usr campaign/hillclimb skills and shared controller. Do not dispatch before XV0 preflight is proven. Correctness and isolation precede all optimization; no delegation to other VMMs in the subject. Use buildlib and the fleet runtime, verify pins, and keep the native ABI seam narrow. XSH owns device models, control, boot, snapshot and policy; do not move them into Rust/C for convenience. No production deployment or untrusted guests, no privileged persistent host changes, no cross-repo writes without explicit authority. Preserve evidence, exact case IDs and independent review. Report blocked or unsupported honestly.
