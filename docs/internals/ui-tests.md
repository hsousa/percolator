# Mac UI-test harness internals

Knobs and helpers of `apps/mac/UITests/Support`. Run policy and invariants: `apps/mac/UITests/AGENTS.md`.

## `TestDaemon` environment (DEBUG daemons only)

- `PERCOLATORD_BINARY`, `PERCOLATOR_HOME`: which daemon, which state dir.
- `PERCOLATOR_TERMINAL_SHELL`: executable terminals spawn instead of the login shell (the harness's fake shell).
- `PERCOLATOR_PROTOCOL_VERSION_OVERRIDE`: positive int; daemon speaks that protocol version (mismatch/drain flows).
- `PERCOLATOR_SIMCTL` / `PERCOLATOR_SIM_WORKER`: fake `simctl` and simulator worker.
- `PERCOLATOR_GIT_STATUS` (`TestDaemon(gitStatus:)`): whether the daemon computes `Session.git`. `TestDaemon` sets `0` unless a suite shows git summaries, so other suites' daemons watch nothing (Core `Git/AGENTS.md`, `GitStatusSwitch`).
- `PERCOLATOR_TEST_PROVIDERS=codex` (`extraProviders`): register extra providers.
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
