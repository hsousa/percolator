# Mac UI tests (`apps/mac/UITests`)

## Run policy
- `scripts/test.sh --ui` only; the shim picks the lane (VM by default; exit 75 = queue timeout). Local screen lane is the person's (`XCSLOT_UI_SCREEN=1`): agents never start it nor `scripts/perf.sh` (#626; read `docs/internals/perf.md` before changing it, its suites, `PerfLoad`; say "perf run needed" before merging transcript/scroll/switch changes).
- Scope with `-only-testing:PercolatorMacUITests/<Suite>`; write the UI test while implementing, run once per issue at verify, then re-run only the failing suite (max 3 retries, then ask); whole lane only before merging an epic or after changing the harness (`PercolatorUITestCase`, launch flags). Wait inside one foreground Bash call with a timeout, never poll a log per turn.
- Check the count (wrong `-only-testing` runs 0; a relaunch after a failed assertion makes `Executed N` count only the last launch): read `docs/internals/ui-tests.md` Run policy details before running.
- iOS lane: `apps/ios/AGENTS.md` (its `FixtureDaemon` mirrors `TestDaemon`).

## Harness
- Real `percolatord` via `TestDaemon`, DEBUG-only env knobs; no real `claude`/`codex`/`gh`/network (fake binaries, `TestDaemon.hostToolsOff`). Read `docs/internals/ui-tests.md` before adding a knob, harness config or Support helper (`FixtureHTTPServer`, `ToolConnectionHelper`, fake simulator captures, drags) or writing waits/drags/ids.
- `TestDaemon.poll` for daemon-side waits, never fixed pauses. Client work during XCUI waits: `Task.detached` (waits block main). Asserted paths in ids are realpath-canonical (`/private/tmp/...`): match by suffix. Click elements normally: every "not hittable" so far was an app AX defect (fix the app, never work around it).
- `Tests/Support/LoopbackHTTPServer` is a byte copy of the Core test file: keep in sync.
