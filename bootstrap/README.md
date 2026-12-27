Run from the repository root with a private scratch directory.

```sh
mkdir -p .work/tmp
export TMPDIR="$PWD/.work/tmp"
bootstrap/buildlib-tasks dev/tasks.xsh run check
bootstrap/xsht api api:linux.ioctl
```

The fleet launcher is unchanged from laputa-systems/buildlib
d2cf4d149c76bf0046e13189de9f01abce1b78b3. Its release supplies the archive
and module rows. Both executable locks use the XVMM XSH release assets.
The standalone checker uses the same target and digest verifier.
The controller resolver in dev/hillclimb.xsh derives from laputa-systems/xfx
912f626baf425852cb6f65e98d51b460260e88f9 with repository-local scratch,
no environment overrides and archive verification on warm runs.
The catalog uses buildlib's signal handling. These sources are Apache 2.0
under [LICENSE](LICENSE). The controller tests run from the verified
distribution root under the XVMM runtime.
