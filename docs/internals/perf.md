# Perf signposts and the perf run (#626)

## Command

`scripts/perf.sh [--load] [--trace] [--yes]` (person only: takes the screen ~15 min, `--trace` ~5, local UI lane; quit Percolator Dev first).

- Runs `RowSwitchPerfUITests/testRowSwitchLatencyMeasurement` + `testLargeTranscriptRowSwitchLatencyMeasurement` (#743: two `LargeTranscript` sessions rebuilt by a daemon restart, then each one's own prompt) + `TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement` with `TEST_RUNNER_PERCOLATOR_PERF=1` (`--load`: `TEST_RUNNER_PERCOLATOR_PERF_LOAD=1`).
- Build = Debug configuration compiled like Release: `SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s`, and `PERCOLATOR_PERF_BUILD=YES` makes `embed-daemon.sh` build the daemon `-c debug -Xswiftc -O` (optimized, but incremental and testable, not whole-module: daemon timings run somewhat above Release). Why not Release: the harness needs the DEBUG-only daemon knobs (scripted shell, catalog probe off, …), the Debug identity/home and no hardened runtime; a Release app also names `Percolator.app`, which the scheme's `PERCOLATORD_BINARY` doesn't. What #466 found Debug inflating is unoptimized code, which this removes. Own DerivedData `.build/perf/DerivedData` (first run builds everything).
- Output `.build/perf/<stamp>-<idle|load>.{xcresult,txt}`; `.txt` = `scripts/perf-summary.sh` (one line per test/metric: median, min, max, n). Tests: `scripts/tests/test-perf.sh`.
- `--trace` (#767): only `testLargeTranscriptRowSwitchLatencyMeasurement`, with `xctrace record --template 'Time Profiler' --instrument os_signpost --attach <pid>` on the app the test launches (found by name `Percolator Dev`, a pid not running at start; hence "quit Percolator Dev first"). The recording ends when the teardown terminates the app; one still running 300 s after the run gets SIGINT. Output adds `<stamp>-<idle|load>.trace` (+ `.trace.log`, xctrace's own output); no trace = exit 1. Read it: `xcrun xctrace export --input <trace> --toc`, then `--xpath '/trace-toc/run/data/table[@schema="os-signpost"]'` (switch windows: `session.switch`, `switch.*`, `transcript.update`) and `[@schema="time-profile"]` (1 ms samples with stacks; bucket the main thread's samples inside each window).
- Numbers: row switch = `Duration (session.switch)` median/max over 10 switches (one per iteration); scroll = `Hitch Time Ratio` (ms per s) over 5 iterations. Baselines live on epic #625 (idle and load, Mac model, date, commit).

## Load (`PerfLoad`, UI test Support)

- One zsh busy loop per active core (default priority) that ends when the test runner's pid is gone (a runner killed by a failed assertion skips teardown), started after the build below produces its first `.o`; also stopped by a teardown block.
- A real build in a terminal (`terminal.open` from the test's client, no UI) of a worktree session the measurement doesn't show (`load`): `TestDaemon.scriptTerminalShell` makes the shell the build: 160 generated generic-heavy Swift files under `<worktree>/.perf-load/src`, `xcrun swiftc -O -c` `nproc` at a time into `.perf-load/build`, rm + repeat forever, one output line per file. Untracked churn wakes the git watcher: perf daemons run `TestDaemon(gitStatus: true)` (the scroll suite only while measuring).

## Signposts

Subsystem `dev.percolator.perf`, `Perf` in PercolatorProtocol (names pinned by `PerfNamesTests`; scripts and UI tests match on them). Off cost: one enabled check per call; message strings built only when recording (`isEnabled` guards where an argument costs).

| category | name | kind | where | message |
|---|---|---|---|---|
| client | `store.apply` | interval | `DaemonStore.apply` (per event) | event name |
| client | `agent.publish` | interval | `AgentSession.publish` | |
| client | `scene.persist` | interval | `WindowStateWriter.perform` (encode + file write on its serial queue, debounced 500 ms; `flushNow` at quit runs it on main, #631) | |
| client | `session.switch` | interval | `SessionSwitchProbe`: begun by `SceneModel.selectedSessionID` set to another session; ended when the CA transaction of the first update with rows of a `TranscriptTableCoordinator` made since that begin (generation token) commits (`SessionSwitchWatch.endAfterCommit`). Dropped unended (never measured) past `maxDuration` 5 s (terminal tab, empty state: the transcript only comes with a later click/prompt) or on a newer begin. App-wide: another window's new transcript can end it. Mac only. | |
| client | `switch.surface.body`, `switch.transcript.make`, `switch.transcript.fill` | interval | click to a phase of the same switch (#743): all begin with `session.switch` on its id, each ends once when a view made for that switch reaches its phase (`SessionSwitchProbe.mark`); a phase never reached, or a dropped switch, stays unended. `testLargeTranscriptRowSwitchLatencyMeasurement` measures them (one median each in `perf.sh`'s summary; step = difference of medians). Phases: `surface.body` first body of the `AgentSurfaceView` built for it (`SessionSwitchMarker`), `transcript.make` `TranscriptTable.makeNSView`, `transcript.fill` start of the coordinator's first update with rows. Split of a switch: click → `surface.body` = workspace, sidebar, layout; → `transcript.make` = surface SwiftUI build down to the table; → `transcript.fill` = until the table's first update WITH rows (a warm agent: the same transaction as `makeNSView`; one whose rows aren't loaded yet: the snapshot's wait, not surface work); → interval end = table update (`transcript.update`) + display pass/commit (drawn cells' first draw: Time Profiler). Probe from `\.sessionSwitchProbe` (nil = `.shared`). | |
| client | `terminal.deliver` | interval | `TerminalSession` per output event on main (#642): replay/live split + handing to renderers (the parse is not in it) | bytes |
| client | `terminal.parse` | interval | `TerminalFeedQueue` per parse batch, off main (renderer's feed worker) | `replay`/`live` + bytes |
| client | `terminal.reattach` | event | `TerminalSession` attaching again | `overflow`/`inputDropped` (daemon notice), `streamEnded` (client ended it: past `byteCapacity` or a byte gap), `bind`, `restart` |
| client | `view.body` | event | body of `AgentSurfaceView`, `Composer`, `StatusBar` (#638: all three count 0 while a reply streams; the transcript and todo strip re-run per publish) | `agent.surface`/`composer`/`statusbar` |
| transcript | `transcript.rows` | interval | `TranscriptBuilder.rows`, `IncrementalTranscript.rows` (one per publish) | |
| transcript | `transcript.update` | interval | `TranscriptTableCoordinator.update` | |
| transcript | `markdown.parse` | interval | `MarkdownBlockCache.parse` (one finished text, #629) | `main` (a transcript's first fill only; during a scroll = a bug) or `background` |
| daemon | `request` | interval | `DaemonServer` per general request: read → response sent, incl. the in-flight cap wait and the person-only gate (an approval wait shows as minutes); not hello/sub/terminal/stream requests | method |
| daemon | `state.write` | interval | `StateStore.write` | |
| daemon | `agent.subscribe` | interval | `DaemonServer.follow` (#648): subscribe (load, rebuild if evicted) to snapshot sent; time to first snapshot. Benchmark: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorCore --filter ColdSnapshotBenchmark` (30 MiB transcript; numbers in `agents.md` Conversation windows and loads) | |
| daemon | `history.rebuild` | interval | `AgentSupervisor.rebuildConversation` / `rebuildOlderConversation` | `recent` or `older` |
| daemon | `session.upserted` | event | `StateStore.publishUpsert` | cause: `StateStore` method, or `updateSession`'s caller `<fileID> <function>`; `held` = a coalesced upsert going out (#630) |
| daemon | `git.spawn` | event | `ProcessRunner.spawn` after `Process.run` of a `git` executable (past `GitGate`; cancelled commands never count) | subcommand (`Git.subcommand`, past global options and their values) |
| daemon | `agent.frame` | event | `ConversationHub.publish` (each agent stream event) | |
| daemon | `agent.send` | event | `DaemonServer.forward` per stream frame sent to a connection; deltas merged behind a busy socket count once (#647), so for one agent with one follower, `agent.send` / `agent.frame` = frames per published event (both are unfiltered by agent: measure with a single streaming agent; N followers send N× the frames) | |

Rates (upserts/s by cause, git spawns/min, frames/s): count events in a trace, e.g. `xcrun xctrace record --template 'Logging' --attach percolatord --time-limit 60s --output x.trace` then `xcrun xctrace export --input x.trace --xpath '/trace-toc/run/data/table[@schema="os-signpost"]'`, or Instruments' os_signpost instrument filtered on the subsystem. Session switch / scroll in Instruments: the same subsystem on the app process.

A new hot path: add the name to `Perf.Name` + `PerfNamesTests` + this table.
