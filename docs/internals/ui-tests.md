# Mac UI-test harness internals

Knobs and helpers of `apps/mac/UITests/Support`. Run policy and invariants: `apps/mac/UITests/AGENTS.md`.

## `TestDaemon` environment (DEBUG daemons only)

- `PERCOLATORD_BINARY`, `PERCOLATOR_HOME`: which daemon, which state dir.
- `PERCOLATOR_TERMINAL_SHELL`: executable terminals spawn instead of the login shell (the harness's fake shell).
- `PERCOLATOR_PROTOCOL_VERSION_OVERRIDE`: positive int; daemon speaks that protocol version (mismatch/drain flows).
- `PERCOLATOR_SIMCTL` / `PERCOLATOR_SIM_WORKER`: fake `simctl` and simulator worker.
- `PERCOLATOR_GIT_STATUS` (`TestDaemon(gitStatus:)`): whether the daemon computes `Session.git`. `TestDaemon` sets `0` unless a suite shows git summaries, so other suites' daemons watch nothing (Core `Git/AGENTS.md`, `GitStatusSwitch`).
- `PERCOLATOR_TEST_PROVIDERS=codex` (`extraProviders`): register extra providers.
- `PERCOLATOR_CLONE_GIT_CONFIG=<home>/clone.gitconfig`: what `project.clone`'s and `project.create`'s git read instead of the host's config (`git.md` Cloning). `TestDaemon.serveClones([address prefix: file:// or server URL])` writes it, `setGitIdentity()` an identity (none otherwise); the iOS `FixtureDaemon` maps `https://git.test/acme/<name>` to its `folders`. Never clone an address it doesn't map (network).
- `PERCOLATOR_REMOTE_ANY_PORT=1`: remote listener binds port 0 whatever port is configured (#780, `scripts/AGENTS.md` Ports).
- `PERCOLATOR_AUTONAME=0` unless `autoName: true` (Core `Sessions/AGENTS.md`); `PERCOLATOR_CATALOG_PROBE=0` (Core `Agents/AGENTS.md`).

## Config

- Every harness `config.json` has a fake `claude.binaryPath` plus `TestDaemon.hostToolsOff` (no real `codex`/`gh`/network; `disk.lowSpace: 0`, so a small VM disk never reclaims free worktrees under a test; the iOS `FixtureDaemon` too) and `namingOnProvider` where autoName is on; a suite needing a fake tool writes its own config.
- Default harness registers Codex unavailable, so UI tests cannot run single-provider.

## Helpers

- `FixtureHTTPServer` serves browser pages; `requestPaths` lets pages report input. Browser-host suites skip without the embedded host.
- `ToolConnectionHelper` acts as the agent's tool connection (site-approval gate, `layout.reveal`): reads the agent's MCP config `<home>/tmp/mcp/*.json` (fake `claude` must be prompted once and stay up: `installRecordedFakeClaude`), connects as `.tool`; `browser.open https://approval.test/...` is gated before host work.
- Fake simulator large capture (#312): `TestDaemon.enableLargeScreenshot(udid:)` writes `<home>/fake-sim/<udid>.largeshot`; the fake `io … screenshot` then emits a ~14 MB noise PNG (`fake-sim/large.png`, generated in the test process) that the daemon downscales.
- Drags: `click(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)` (sidebar `.slow` + 0.6 s hold); wait for UI to settle after a drop; `press(forDuration:...)` starts no SwiftUI drag; no mid-drag queries (assert overlay ids absent only).

## Marketing captures (#1185)

- `scripts/capture-marketing.sh`: Mac = `MarketingCaptureUITests` through the plain `xcodebuild` (VM lane, `XCSLOT_VM_DISPLAY=1440x900pt`) on the #1182 demo scene; iPhone = `IPhoneCaptureUITests` via `test.sh --ui-ios` (`PERCOLATOR_IOS_DEVICE_TYPE`, default iPhone 17 Pro Max = 6.9" App Store size; 1320x2868). Attachments `<mac|ios>-<state>[-screen]-<appearance>.png` -> `xcresulttool export attachments` -> crops (points x `scale`, 2 Mac / 3 iPhone; a crop ending on an edge goes through a 1 px pad: sips ignores it otherwise) per `website/captures.json` ; a `popover` entry (#1223) instead crops the popover's own frame (`attachFrame` -> `<prefix>-<popover>-<appearance>.json`: the `app.popovers` element = the popover window, glass body 13 pt in on every side, arrow in the bottom 13) and cuts it out by its shape (19 pt corner + measured arrow, `magick`), transparent around it: the page adds the drop shadow and margin -> `website/src/assets/captures/*.webp` (cwebp lossless: the build encodes the served files, a lossy source would be compressed twice) + `build/app-store/{mac,iphone}/<n>-<name>.png`. Runs in `.build/capture/<stamp>-<all|mac|ios>/` (`PERCOLATOR_CAPTURE_KEEP` 3, `retention.sh`); `--from <run>` re-crops one (the apps it holds).
- The shims' installed xcslot must have `XCSLOT_VM_DISPLAY`; until Percolator ships it: `xcslot shims install <dir>` from `scripts/checkout-xcslot.sh`'s binary and put `<dir>` first on PATH.
- `MarketingCaptureUITests` skips unless `PERCOLATOR_CAPTURE=1` (`TEST_RUNNER_` from `scripts/capture-marketing.sh`): a fresh `percolator-ui-harness demo` per appearance (`<products>/percolator-ui-harness`, under `/tmp/pcap-*`), app with `-UITesting -SkipDaemonRegistration`, the 1280x760 frame, `-AppleShowScrollBars WhenScrolling` (the VM's mouse shows legacy scrollers) and, for dark, `-PercolatorDarkAppearance` (DEBUG + `-UITesting`: `NSApp.appearance` darkAqua; `-AppleInterfaceStyle` doesn't reach the app). Dark also sets the browser tab's own appearance (⋯ > Appearance > Dark: the page renders in the browser host process). A missing control fails the test (never a silent skip). Attaches each state PNG + the harness/daemon logs (the scene lives in the VM).
- `IPhoneCaptureUITests`: the demo (`-PercolatorDemo -PercolatorDemoScreenshot`, no `-UITesting`: its size-class overlay would show), one launch per session (#1194: a second session's waiting card is missing), `look` per appearance, teardown clears the status bar.
- The demo simulator's device list arrives seconds after its tab: the suite waits for `simulator-device-button` to name the device before the hero shot.

## Run policy details (moved from UITests/AGENTS.md)
- `scripts/test.sh --ui` = one `xcodebuild test`; the shim picks the lane (`docs/ui-tests-vm.md`).
- VM lane (`tart` + this Xcode's `xcslot-golden-<build>` image): throwaway Tart macOS VM clone; never touches screen/host apps/`~/.percolator-dev`; works while host locked; any worktree/background subagent/agent loop may use it concurrently; max 2 VMs (Apple license) = xcslot pool `vm` (`XCSLOT_VM_BUDGET`); extra runs queue.
- Local lane (no image): refused (`.percolator.json` `uiTests.screen: false`; agents get `XCSLOT_UI_SCREEN=0`) unless the person runs `XCSLOT_UI_SCREEN=1 scripts/test.sh --ui …`: takes the screen. Only for a UI-flow change (sheet, route, tab, menu command, a11y id, launch-arg behavior) or UI bug fix; announce first ("UI tests will take over the screen for ~N min"); never from a background subagent/agent loop; one at a time across worktrees (Debug state shared); Percolator Dev not running.
- Counting: a wrong `-only-testing` name or a file excluded from the target silently runs 0 (a VM run exits 1 on a green run with zero tests). A failed assertion ends the runner (`continueAfterFailure = false`); xcodebuild relaunches it for the rest ("Restarting after unexpected exit…") and the final `Executed N` (and xcsift totals) count only the last launch: count `Test Case … passed|failed` lines or the xcresult (`.build/xcslot-vm/results/<run>/`). A relaunch then green exits 1 (#882).
- Wait inside one foreground Bash call with a timeout, never poll a log per turn.

## Harness details
- `PercolatorUITestCase`: `@MainActor`, launches with `-ApplePersistenceIgnoreState YES` (unless `restoresWindows`; a stale reopen-windows alert blocks the window). Client work during XCUI waits: `Task.detached` (waits block main). Every "not hittable" so far was an app AX defect: click normally. Asserted paths in ids are realpath-canonical (`/private/tmp/...`): match by suffix.
- Drags: no mid-drag queries (assert overlay ids absent only); `press(forDuration:...)` starts no SwiftUI drag.
