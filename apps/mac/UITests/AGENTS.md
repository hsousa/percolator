# Mac UI tests (`apps/mac/UITests`)

## Run policy
`scripts/test.sh --ui` picks the lane; never `xcodebuild` directly. `PERCOLATOR_UI=vm|local|auto` overrides (`local` refused without `PERCOLATOR_ALLOW_LOCAL=1`); agents never set either.
- VM lane (`tart` + `percolator-golden` image exist, `CI` unset; `scripts/test-vm.sh`, `docs/ui-tests-vm.md`): throwaway Tart macOS VM clone; never touches screen/host apps/`~/.percolator-dev`; works while host locked; any worktree/background subagent/agent loop may use it concurrently; max 2 VMs (Apple license) = xcslot pool `vm` (`XCSLOT_VM_BUDGET`), extra runs queue (exit 75 = none in time).
- Local lane (fallback: CI, other Mac, no image): takes this Mac's screen, prints a notice. Only for a UI-flow change (sheet, route, tab, menu command, a11y id, launch-arg behavior) or UI bug fix; announce first ("UI tests will take over the screen for ~N min"); never from a background subagent or agent loop; one at a time across worktrees (Debug state shared); Percolator Dev not running.
- Agents never start the local lane (VM lane exists) or `scripts/perf.sh` (#626; read `docs/internals/perf.md` before changing it, its suites, `PerfLoad`): say "perf run needed" before merging transcript/scroll/switch changes.
- Both lanes: scope with `-only-testing:PercolatorMacUITests/<Suite>`; write the UI test while implementing, run once per issue at verify (not after each edit), then re-run only the failing suite (max 3 retries, then ask); whole lane only before merging an epic or after changing the harness (`PercolatorUITestCase`, launch flags). Wait inside one foreground Bash call with a timeout, never poll a log per turn.
- Check the count: a wrong `-only-testing` name or a file excluded from the target silently runs 0; VM lane exits 3 on a green run with zero tests. A failed assertion ends the runner (async tests, `continueAfterFailure = false`); xcodebuild relaunches it for the rest ("Restarting after unexpected exit…") and the final `Executed N` (and xcsift totals) count only the last launch: count `Test Case … passed|failed` lines or the xcresult (`.build/vm-results/<run>/`).
- iOS lane: `apps/ios/AGENTS.md` (its `FixtureDaemon` mirrors `TestDaemon`).

## Harness
- Real `percolatord` via `TestDaemon`, DEBUG-only env knobs; no real `claude`/`codex`/`gh`/network (fake binaries, `TestDaemon.hostToolsOff`). Read `docs/internals/ui-tests.md` before adding a knob, a harness config or a Support helper (`FixtureHTTPServer`, `ToolConnectionHelper`, fake simulator captures, drags).
- `PercolatorUITestCase`: `@MainActor`, launches with `-ApplePersistenceIgnoreState YES` (unless `restoresWindows`; a stale reopen-windows alert blocks the window). `TestDaemon.poll` for daemon-side waits, never fixed pauses. Client work during XCUI waits: `Task.detached` (waits block main). Click elements normally: every "not hittable" so far was an app AX defect. Asserted paths in ids are realpath-canonical (`/private/tmp/...`): match by suffix.
- Drags: no mid-drag queries (assert overlay ids absent only); `press(forDuration:...)` starts no SwiftUI drag.
- `Tests/Support/LoopbackHTTPServer` is a byte copy of the Core test file: keep in sync.
