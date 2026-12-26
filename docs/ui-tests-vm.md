# UI tests in a macOS VM

A plain `xcodebuild test` of the Mac app runs its UI-test bundles in a throwaway clone of a golden [Tart](https://github.com/openai/tart) VM: the `xcodebuild` shim routes them (ADR 0029, #1043; `docs/internals/xcslot.md` VM routing). The VM has its own screen, apps and `~/.percolator-dev`, so the run never touches the host, can run from a background agent, and works while the host is locked. This repo's lane is that plain command (#1011):

```bash
scripts/test.sh --ui -only-testing:PercolatorMacUITests/SidebarUITests 2>&1 | xcsift -f toon -E   # one suite
scripts/test.sh --ui 2>&1 | xcsift -f toon -E                                                       # the whole UI lane
```

Without the image (or Tart) the UI side runs on this screen only where that is allowed: `XCSLOT_UI_SCREEN=1` for the run, else the daemon's choice for the project (agents never by default), else `.percolator.json` `uiTests.screen`. This repo sets `"screen": false`, so `XCSLOT_UI_SCREEN=1 scripts/test.sh --ui …` is how the person runs it locally. Inside a guest by hand, `XCSLOT_DISABLE=1` runs locally there and never routes again. Results land in `<worktree>/.build/xcslot-vm/results/<stamp>-<slot>/` (newest 5 kept, `XCSLOT_VM_RESULTS_KEEP`); exit codes are xcslot's (`packages/PercolatorSlots/AGENTS.md`). The clone's screen is the image's (1024×768 pt) unless `XCSLOT_VM_DISPLAY=<W>x<H>[pt|px]` sets it for the run (`1440x900pt` = a 2880×1800 retina screen; `scripts/capture-marketing.sh` uses it).

## Building images with `xcslot vm image`

The golden images, one per Xcode build, shared by every project on the Mac. Needs Apple Silicon, Tart (`brew install openai/tools/tart`; `brew trust --formula openai/tools/tart openai/tools/softnet` first) and about 150 GB free. Percolator's Settings set one up from the app (#1045).

```bash
xcslot vm image create     # the image for this Mac's Xcode (xcslot-golden-<build>); a second run says it exists
xcslot vm image update     # create if missing, then delete the images of other Xcode builds (never one in use)
xcslot vm image status     # tart, images, whether this Xcode has one (--json for tools)
xcslot vm image delete     # this Xcode's image, or `delete <build>`
```

`--source <ref>` overrides Cirrus Labs' `macos-golden-gate-xcode:<Xcode version>` (a beta without a tag), `--cpu`/`--memory` the VM's 4 / 8192 MB. The base image already carries the Accessibility and Automation grants; only if a UI test stalls on a prompt, allow it in the VM window (`tart run xcslot-golden-<build>`): those grants cannot be scripted. `scripts/capture-marketing.sh` also needs an iOS simulator runtime in the image, which the base image may lack (27.3 has only visionOS, #1584): in the guest, `xcodebuild -downloadPlatform iOS -architectureVariant arm64`; a rebuilt image needs it again. Rebuild (`update`) whenever this Mac's Xcode changes: a guest whose Xcode differs fails the run. The old hand-built `percolator-golden` image is unused: `tart delete percolator-golden`.

## Acceptance checks

- A suite passes in the VM with the host locked.
- Two worktrees running at once both finish; a third waits for a seat (pool `vm`, budget 2: Apple's license allows two macOS VMs per host).
- `RestoreUITests` fail only on the author's own Mac's screen (#108: no window state saved after ⌘Q) and pass in the VM: run them there.
