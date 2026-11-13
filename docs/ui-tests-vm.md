# UI tests in a macOS VM

`scripts/test-vm.sh` runs `scripts/test.sh --ui` inside a throwaway clone of a golden [Tart](https://github.com/openai/tart) VM. The VM has its own screen, apps and `~/.percolator-dev`, so the run never touches the host, can run from a background agent, and works while the host is locked.

```bash
scripts/test.sh --ui -only-testing:PercolatorMacUITests/SidebarUITests 2>&1 | xcsift -f toon -E   # one suite
scripts/test.sh --ui 2>&1 | xcsift -f toon -E                                                       # the whole UI lane
```

`scripts/test.sh --ui` chooses the lane itself. It uses the VM when `tart` and the `percolator-golden` image exist and `CI` is unset, and otherwise runs on the host's own screen (printing a notice), so CI, another Mac without the image, and a checkout elsewhere keep working with no change. `PERCOLATOR_UI=vm` forces the VM and fails with exit 6 when it isn't there; `PERCOLATOR_UI=local` forces the host and is refused unless `PERCOLATOR_ALLOW_LOCAL=1` is set too, since it takes over the screen (the automatic fallback on a Mac with no image is not affected). Inside the guest the run never routes again (`PERCOLATOR_UI_IN_VM`). `scripts/test-vm.sh` takes the same arguments if you want the VM explicitly.

Arguments go to `scripts/test.sh --ui` in the guest; the output is raw xcodebuild output, and results land in `<worktree>/.build/vm-results/<stamp>-slotN/` (`ui.log`, `results.xcresult`). The exit status is the tests' own, `3` if the lane ran zero tests (a wrong `-only-testing` name or a file missing from the project), `5` if the VM wouldn't boot, `6` if `tart` or the image is missing, `75` if no slot freed up in time. `124` if xcslot killed a hung run (the VM lane allows 3 h / 30 min without output or CPU; report `hangs/` in the xcslot home). Environment knobs are listed at the top of the script.

## How a run works

1. **Slot.** Apple's license allows two macOS VMs per host, so a run queues through `scripts/xcslot` for a slot in pool `vm` (budget 2, `XCSLOT_VM_BUDGET`) and one in pool `xcode`, machine-wide with every other build and test job (`scripts/xcslot status` shows the queue). Wait limit `XCSLOT_MAX_WAIT` (3600 s); no slot in time exits 75. The guest runs with `XCSLOT_DISABLE=1`, so nothing queues inside it. With xcslot disabled or failing open the 2-VM cap is not enforced. Clones left by crashed runs are removed by the next run.
2. **Clone.** `tart clone percolator-golden percolator-run-<slot>` (APFS copy-on-write, about a second, almost no disk), booted headless. Every run starts from the golden image, so `~/.percolator-dev`, window-restoration data and Keychain entries cannot leak between runs. The golden image itself is never booted by the script.
3. **Copy in.** The worktree as git sees it (tracked and untracked, never ignored) is streamed into the guest with `tar` over `tart exec`.
4. **Run.** `scripts/test.sh --ui …` in the guest, ad-hoc signed (`CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=`), because the guest has no signing certificate; the checked-in project and xcconfigs are untouched.
5. **Collect and clean up.** The result bundle and log are copied out; the clone is stopped and deleted and the slot released, also on failure or Ctrl-C. `PERCOLATOR_VM_KEEP=1` stops but keeps the clone for debugging (renamed to `percolator-keep-<slot>`, outside the next run's leftover sweep; `tart run percolator-keep-<slot>`; delete it by hand).

Tests for the scripts: `scripts/tests/test-vm.sh` (queueing through the real xcslot, cleanup, exit codes) and `scripts/tests/test-ui-routing.sh` (lane choice), both with a stub `tart`, no VM.

## Rebuilding the golden image

The image is `percolator-golden`: Cirrus Labs' macOS 27 Xcode image plus our tools. Host requirements: Apple Silicon, macOS 27, Tart 2.33 or newer, about 150 GB free (the image is 85 GB on disk).

```bash
brew tap openai/tools    # needs the formulae trusted: brew trust --formula openai/tools/tart openai/tools/softnet
brew install openai/tools/tart    # also needs the Command Line Tools for Xcode 27 (xcode-select --install)

tart pull ghcr.io/cirruslabs/macos-golden-gate-xcode:27     # macOS 27 with Xcode 27.0, brew, auto-login, SSH (admin/admin)
tart clone ghcr.io/cirruslabs/macos-golden-gate-xcode:27 percolator-golden
tart set percolator-golden --cpu 4 --memory 8192            # two VMs at once = 16 GB of host RAM
tart run percolator-golden --no-graphics &
tart exec percolator-golden sh -c 'eval "$(/opt/homebrew/bin/brew shellenv)"; brew install xcsift'
tart exec percolator-golden sh -c 'xcodebuild -version; swift --version'   # Xcode 27.0, Swift 6.4
tart stop percolator-golden
```

Before using it for real, run one suite by hand in the VM window (`tart run percolator-golden`, then in the guest `scripts/test.sh --ui -only-testing:PercolatorMacUITests/SidebarUITests …`) to see whether macOS asks for Accessibility or Automation access. As built, `SidebarUITests` ran without any prompt; the base image appears to carry the grants. Those grants cannot be set from the command line (`tccutil` only resets), so if a future image asks, click Allow once in the VM window, then stop the VM; the grant is saved in the image.

Rebuild when Xcode or the macOS version moves (the Cirrus tag follows their builds) or when `xcsift` needs a bump. Xcode 27.0 reads the checked-in JSON projects (only writing them needs 27.2), so an image keeps working until its Xcode no longer builds the apps. Pulling a newer `:27` tag and repeating the steps above is the whole procedure.

## Acceptance checks

- A suite passes through `scripts/test-vm.sh` with the host locked.
- Two worktrees running at once both finish; a third waits for a slot.
- The whole lane passes in the VM (41 tests, two clean runs in a row). The first VM runs failed for reasons that were not about restore: the app crashed in `NSToolbarItemViewer` as a session was selected (#179, fixed by dropping the customizable toolbar), the window titles carry the subtitle ("feature – demo"), the force-kill tests looked for a session name in `windows.json` (it holds ids), and tabs' titles and close buttons were "not hittable" (#174, #299: an AppKit overlay on each tab, the middle-click catcher from #255, made the accessibility hit test answer the tab for every point over it; fixed in the app; a non-home strip's first tab took the whole row's AX frame (#174) and the workspace's tab-drop destination answered the hit test over every surface (#299) until the strip and the workspace row got their own accessibility containers; tests click elements normally, no coordinate-click helper). `RestoreUITests` fail only on the author's own Mac's local lane (#108: no window state saved after ⌘Q), and pass in the VM; closed as VM-only/environmental, so run them in the VM lane.
