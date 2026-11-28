# 0029. Any project's Mac UI tests run in a Tart VM driven by xcslot

- Status: Accepted; amended by 0030, 0031
- Issue: #1012

## Context

Mac UI tests take over the host's screen and keyboard and fail while the host is locked. This repo avoids that with `scripts/test-vm.sh`: build on the host, run in a throwaway clone of a golden Tart VM (`docs/ui-tests-vm.md`). Only this repo gets that lane. Percolator and `xcslot` features are project-agnostic (#1005): a project with no scripts and no knowledge of xcslot gets them from the daemon's PATH shims. xcslot already owns machine-wide queueing (`vm` pool, budget 2: Apple's licence allows two macOS VMs per host) and works without Percolator (user shims). Tart is a third-party CLI (Fair Source licence). The products embed the host's XCTest, so the guest's Xcode must be the same build. With per-checkout simulators (ADR 0027), iOS UI tests never take over the Mac's screen.

## Decision

The VM engine lives in xcslot (`PercolatorSlots`: pure plan in `Slots/`, I/O in `Sources/xcslot`), with two entry points: `xcslot vm test <xcodebuild args>`, and the `xcodebuild` shim, which routes a recognised Mac UI run to it. A run is recognised as `test` or `test-without-building` on a macOS (or absent) destination whose `.xctestrun` holds a bundle with `IsUITestBundle`. A mixed run is split by bundle: unit bundles on the host, UI bundles in the VM, results merged, exit = the worse of the two. It is automatic per host when Tart is on PATH (`XCSLOT_TART`) and an image matching the host's active Xcode build exists. Without one the run stays local (screen pool) with a warning line. Tart is an optional external CLI, never bundled. xcslot builds the images (`xcslot vm image create|update|status|delete`), one per Xcode build, shared by every project on the host. The daemon only shows jobs and results, prunes them, and offers setup in Settings by calling xcslot.

Rejected: an engine in the daemon (nothing would work without Percolator, a VM run would have to survive the idle restart of ADR 0006; reconsidered in its own design issue). An MCP tool as the entry point (terminals and scripts get nothing). Bundling Tart (redistribution terms). Our own Virtualization.framework runner (a large subsystem; exploration issue). One image with a hard failure on Xcode drift (agents would fail after every Xcode update).

## Consequences

- No project needs a script or config for VM UI tests; this repo's `test-vm.sh` and the UI routing in `test.sh` move onto it (#1011).
- The guest gets only the git view (`git ls-files -co --exclude-standard`; a non-git checkout copies the whole dir minus build dirs) plus the products, at the same absolute paths. The env it gets is `TEST_RUNNER_*` + `XCSLOT_DISABLE=1`. Host builds are ad-hoc signed into `<checkout>/.build/xcslot-vm/DerivedData` (the caller's settings win). Apps that need a signing team in the guest don't launch there.
- Exit codes are the tests' own plus xcslot's 75/124. Any VM failure is 1 with an `xcslot: vm …` line; there are no VM-specific codes.
- Results go to the caller's `-resultBundlePath` and to `<checkout>/.build/xcslot-vm/results/<stamp>-<seq>/` (newest 5 kept by xcslot; the daemon prunes the same glob for every checkout with no project config).
- Images cost about 85 GB each; superseded ones are deleted by `image update`. Disk accounting of images is the daemon's.
- iOS UI tests are not routed (ADR 0027 covers them; #448 closed).
- Invariants go to `packages/PercolatorSlots/AGENTS.md` with the first implementation.
