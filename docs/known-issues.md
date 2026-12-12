# Known issues

## Intel `ocloc` 26.27 segfaults when compiling for Battlemage (`bmg`) — December 2026, deferred

**Symptom.** Every GPU target fails to link (`xenithium-server`, `xenithium-probe`, `xenithium-bake`, and the GPU
`test-*` gates): `icpx` invokes `/usr/bin/ocloc … -spirv_input -device bmg`, and `ocloc` dies with
`Segmentation fault (core dumped)` → `icpx: error: gen compiler command failed due to signal`. The host (CPU-only)
gates are unaffected and all pass (49/49 at the rc9 merge).

**Root cause (status: toolchain, not this repo).** `intel-ocloc` 26.27.39122.14-1 with `libigc1` 1.0.17791.18 and
`libigc2` 2.40.14 (Ubuntu 26.10 "stonking", universe). `bmg` is the only device this `ocloc` knows, and it segfaults
on valid SPIR-V input. Tried without effect: `apt install --reinstall intel-ocloc libigc1 libigc2`; `intel-ocloc-legacy`
(24.35) is not installed and `/usr/bin/ocloc-24.35.0` does not exist, so the alternatives offer only 26.27.1.

**Impact on the host this fork runs on.** The running server kept running on its own process image after the failed
rebuild deleted the file; it was rescued back with `cp /proc/<pid>/exe build/xenithium-server` and is additionally
backed up at `~/.local/share/bline/backup/xenithium-server.pre-ocloc-bug`. The supervisor can restart it from
`build/xenithium-server` as usual. The pre-merge source stays available in the worktree `../b-line-old`
(branch `backup-before-upstream-sync`, commit `ef64f1b`) — build it with `scripts/build-host.sh` once a working
`ocloc` exists.

**Fix paths (later, in order of preference).** (1) An `ocloc` update or a bug report to Intel with a minimal
SPIR-V repro; (2) `intel-ocloc-legacy` 24.35 if it becomes installable and its backend handles `bmg`; (3) a
oneAPI compiler whose `ocloc` works for Battlemage. Until then: do not push or rebuild GPU targets expecting a
link — the rc9 merge (`f98e360`) is code-verified (host gates) but not build-verified on this toolchain.

**Status.** Deferred by the host owner on 12 December 2026. Nothing in the repository needs to change; this is an
environment/toolchain issue.