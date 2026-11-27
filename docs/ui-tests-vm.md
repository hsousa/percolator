# UI tests in a macOS VM

`scripts/test-vm.sh` runs `scripts/test.sh --ui` inside a throwaway clone of a golden [Tart](https://github.com/openai/tart) VM. The VM has its own screen, apps and `~/.percolator-dev`, so the run never touches the host, can run from a background agent, and works while the host is locked.

```bash
scripts/test.sh --ui -only-testing:PercolatorMacUITests/SidebarUITests 2>&1 | xcsift -f toon -E   # one suite
scripts/test.sh --ui 2>&1 | xcsift -f toon -E                                                       # the whole UI lane
```

`scripts/test.sh --ui` chooses the lane itself. It uses the VM when `tart` and the `percolator-golden` image exist and `CI` is unset, and otherwise runs on the host's own screen (printing a notice), so CI, another Mac without the image, and a checkout elsewhere keep working with no change. `PERCOLATOR_UI=vm` forces the VM and fails with exit 6 when it isn't there; `PERCOLATOR_UI=local` forces the host and is refused unless `PERCOLATOR_ALLOW_LOCAL=1` is set too, since it takes over the screen (the automatic fallback on a Mac with no image is not affected). By hand inside a guest, `PERCOLATOR_UI_IN_VM=1 XCSLOT_DISABLE=1 scripts/test.sh --ui` runs locally there and never routes again. `scripts/test-vm.sh` takes the same arguments if you want the VM explicitly.

Test-only arguments (`-only-testing`, iterations, retries; `scripts/test-args.sh`) go to the guest's test run, the rest (build settings, `-configuration`) to the host build. The output is raw xcodebuild output, and results land in `<worktree>/.build/vm-results/<stamp>-<slot>/` (`ui.log`, `results.xcresult`); a run's end removes all but the newest 5 folders (`PERCOLATOR_VM_RESULTS_KEEP`). The exit status is the tests' own, `3` if the lane ran zero tests (a wrong `-only-testing` name or a file missing from the project), `5` if the VM wouldn't boot, `6` if `tart` or the image is missing, `7` if the guest's Xcode isn't this Mac's (rebuild the image, below), `75` if no slot freed up in time, `124` if xcslot killed a hung step (the test step allows 3 h / 30 min without output or CPU; report `hangs/` in the xcslot home), or a failed host build's status. Environment knobs are listed at the top of the script.

## How a run works

Only the build and the boot hold an `xcode` ticket (#684). The tests mostly wait (launches, animations, accessibility queries), so while they run `xcslot status` shows the VM's `vm` seat and a `tests` ticket, never an `xcode` one, and builds and unit runs keep the CPU.

1. **Build on the host.** `xcodebuild build-for-testing` of the app and the UI-test bundle under an `xcode` ticket (`build ui vm`), ad-hoc signed (`CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=`: the guest has no signing certificate) into its own DerivedData, `.build/vm-derived`, so the normal Debug build is never re-signed. The checked-in project and xcconfigs are untouched.
2. **Seat.** Apple's license allows two macOS VMs per host, so the run queues through `scripts/xcslot` for a seat in pool `vm` (budget 2, `XCSLOT_VM_BUDGET`), machine-wide (`scripts/xcslot status` shows the queue). Wait limit `XCSLOT_MAX_WAIT` (3600 s); no slot in time exits 75. With xcslot disabled or failing open the 2-VM cap is not enforced. Clones left by crashed runs are removed by the next run.
3. **Clone and boot.** `tart clone percolator-golden percolator-run-vm<seq>` (APFS copy-on-write, about a second, almost no disk), booted headless under a short `xcode` ticket of its own (`boot ui vm`). Every run starts from the golden image, so `~/.percolator-dev`, window-restoration data and Keychain entries cannot leak between runs. The golden image itself is never booted by the script.
4. **Check Xcode.** The products embed this Mac's XCTest and run against the guest's testing services, so the guest's `xcodebuild -version` must equal this Mac's; otherwise the run stops with exit 7.
5. **Copy in.** The worktree as git sees it (tracked and untracked, never ignored) and the built products are streamed into the guest with `tar` over `tart exec`, at the same absolute paths as on this Mac (created with the image's passwordless `sudo`): the tests find their fixtures by `#filePath`, and the `.xctestrun` and the scheme's `PERCOLATORD_BINARY` name products by path.
6. **Run.** `xcodebuild test-without-building -xctestrun …` in the guest under pool `tests` (`ui vm`, no build budget); its watchdog sees the guest output and writes the hang report on this Mac.
7. **Collect and clean up.** The result bundle and log are copied out; the clone is stopped and deleted and the seat released, also on failure or Ctrl-C. `PERCOLATOR_VM_KEEP=1` stops but keeps the clone for debugging (renamed to `percolator-keep-<slot>`, outside the next run's leftover sweep; `tart run percolator-keep-<slot>`; delete it by hand).

Tests for the scripts: `scripts/tests/test-vm.sh` (queueing through the real xcslot, cleanup, exit codes) and `scripts/tests/test-ui-routing.sh` (lane choice), both with a stub `tart`, no VM.

## Building images with `xcslot vm image`

The way to build the golden images `xcslot vm test` uses, one per Xcode build, shared by every project on the Mac. Needs Apple Silicon, Tart (`brew install openai/tools/tart`, trusted as below) and about 150 GB free.

```bash
xcslot vm image create     # the image for this Mac's Xcode (xcslot-golden-<build>); a second run says it exists
xcslot vm image update     # create if missing, then delete the images of other Xcode builds (never one in use)
xcslot vm image status     # tart, images, whether this Xcode has one (--json for tools)
xcslot vm image delete     # this Xcode's image, or `delete <build>`
```

`--source <ref>` overrides Cirrus Labs' `macos-golden-gate-xcode:<Xcode version>` (a beta without a tag), `--cpu`/`--memory` the VM's 4 / 8192 MB. The base image already carries the Accessibility and Automation grants; only if a UI test stalls on a prompt, allow it in the VM window (`tart run xcslot-golden-<build>`): those grants cannot be scripted.

## Rebuilding the golden image

This repo's own lane (`test-vm.sh`, until #1011) still uses `percolator-golden`, built by hand. The image is `percolator-golden`: Cirrus Labs' macOS 27 Xcode image plus our tools. Host requirements: Apple Silicon, macOS 27, Tart 2.33 or newer, about 150 GB free (the image is 85 GB on disk).

```bash
brew tap openai/tools    # needs the formulae trusted: brew trust --formula openai/tools/tart openai/tools/softnet
brew install openai/tools/tart    # also needs the Command Line Tools for Xcode 27 (xcode-select --install)

xcodebuild -version                                          # this Mac's Xcode: the image's tag must match it (27.2 here)
tart pull ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2    # macOS 27 with Xcode 27.2, brew, auto-login, SSH (admin/admin, passwordless sudo)
tart clone ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2 percolator-golden
tart delete ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2  # the pulled copy (~60 GB) is not needed once cloned; `tart list` may also show it by digest (`…@sha256:…`): delete that row too
tart set percolator-golden --cpu 4 --memory 8192            # two VMs at once = 16 GB of host RAM
tart run percolator-golden --no-graphics &
tart exec percolator-golden sh -c 'eval "$(/opt/homebrew/bin/brew shellenv)"; brew install xcsift'
tart exec percolator-golden sh -c 'xcodebuild -version; swift --version; sudo -n true'   # this Mac's Xcode build, Swift 6.4
tart stop percolator-golden
```

Before using it for real, run one suite by hand in the VM window (`tart run percolator-golden`, then in the guest `scripts/test.sh --ui -only-testing:PercolatorMacUITests/SidebarUITests …`) to see whether macOS asks for Accessibility or Automation access. As built, `SidebarUITests` ran without any prompt; the base image appears to carry the grants. Those grants cannot be set from the command line (`tccutil` only resets), so if a future image asks, click Allow once in the VM window, then stop the VM; the grant is saved in the image.

Rebuild whenever this Mac's Xcode changes (the lane exits 7 until the image's Xcode is the same build; Cirrus tags follow Xcode versions, `macos-golden-gate-xcode:<version>`), when the macOS version moves, or when `xcsift` needs a bump. Pull the new image, clone it under another name and delete the pulled copy right after the clone (`tart delete <ghcr name>`, as above), set the clone up, check it, then `tart rename percolator-golden percolator-golden-old` and rename the new one in; delete the old one once a run passes. Don't run `scripts/gc.sh` between the pull and the clone: with `percolator-golden` present it deletes every pulled image.

## Acceptance checks

- A suite passes through `scripts/test-vm.sh` with the host locked.
- Two worktrees running at once both finish; a third waits for a slot.
- The whole lane passes in the VM (41 tests, two clean runs in a row). The first VM runs failed for reasons that were not about restore: the app crashed in `NSToolbarItemViewer` as a session was selected (#179, fixed by dropping the customizable toolbar), the window titles carry the subtitle ("feature – demo"), the force-kill tests looked for a session name in `windows.json` (it holds ids), and tabs' titles and close buttons were "not hittable" (#174, #299: an AppKit overlay on each tab, the middle-click catcher from #255, made the accessibility hit test answer the tab for every point over it; fixed in the app; a non-home strip's first tab took the whole row's AX frame (#174) and the workspace's tab-drop destination answered the hit test over every surface (#299) until the strip and the workspace row got their own accessibility containers; tests click elements normally, no coordinate-click helper). `RestoreUITests` fail only on the author's own Mac's local lane (#108: no window state saved after ⌘Q), and pass in the VM; closed as VM-only/environmental, so run them in the VM lane.
