# Perf signposts and the perf run (#626)

## Command

`scripts/perf.sh [--load] [--trace] [--yes]` (person only: takes the screen ~20 min, `--trace` ~5, local UI lane; quit Percolator Dev first).

- Runs `RowSwitchPerfUITests/testRowSwitchLatencyMeasurement` + `testLargeTranscriptRowSwitchLatencyMeasurement` (#743: two `LargeTranscript` sessions streamed live, served from the conversation store after a clean daemon restart, then each one's own prompt) + `TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement` + `testScrollingIntoAnEarlierPageHitchMeasurement` (#768) with `TEST_RUNNER_PERCOLATOR_PERF=1` (`--load`: `TEST_RUNNER_PERCOLATOR_PERF_LOAD=1`).
- Build = Debug configuration compiled like Release: `SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s`, and `PERCOLATOR_PERF_BUILD=YES` makes `embed-daemon.sh` build the daemon `-c debug -Xswiftc -O` (optimized, but incremental and testable, not whole-module: daemon timings run somewhat above Release). Why not Release: the harness needs the DEBUG-only daemon knobs (scripted shell, catalog probe off, …), the Debug identity/home and no hardened runtime; a Release app also names `Percolator.app`, which the scheme's `PERCOLATORD_BINARY` doesn't. What #466 found Debug inflating is unoptimized code, which this removes. Own DerivedData `.build/perf/DerivedData` (first run builds everything).
- Output `.build/perf/<stamp>-<idle|load>.{xcresult,txt}`; `.txt` = `scripts/perf-summary.sh` (one line per test/metric: median, min, max, n). Only the newest 5 runs (`PERCOLATOR_PERF_KEEP`) keep `.xcresult`/`.trace`; every `.txt` stays. Tests: `scripts/tests/test-perf.sh`.
- `--trace` (#767): only `testLargeTranscriptRowSwitchLatencyMeasurement`, with `xctrace record --template 'Time Profiler' --instrument os_signpost --attach <pid>` on the app the test launches (found by name `Percolator Dev`, a pid not running at start; hence "quit Percolator Dev first"). The recording ends when the teardown terminates the app; one still running 300 s after the run gets SIGINT. Output adds `<stamp>-<idle|load>.trace` (+ `.trace.log`, xctrace's own output); no trace = exit 1. Read it: `xcrun xctrace export --input <trace> --toc`, then `--xpath '/trace-toc/run/data/table[@schema="os-signpost"]'` (switch windows: `session.switch`, `switch.*`, `transcript.update`) and `[@schema="time-profile"]` (1 ms samples with stacks; bucket the main thread's samples inside each window).
- Numbers: row switch = `Duration (session.switch)` median/max over 10 switches (one per iteration); scroll = `Hitch Time Ratio` (ms per s) over 5 iterations, one line per test. Baselines live on epic #625 (idle and load, Mac model, date, commit).
- Earlier-page scroll (#768): the over-answers test scrolls rows already laid out (0 hitches before and after #729 on #625's Mac). This one measures only `load-earlier` clicked at the top of the newest window (1 MiB snapshot of `LargeTranscript`), then 12 x 1500 pt wheel up into the page and back, no lookup and no wait in between: the page (up to 200 items / 4 MiB) is inserted above the viewport and its rows laid out (cold layouts, placeholders upgraded) under the scroll. What has landed by which scroll is the app's and daemon's timing, not the test's. Per iteration, unmeasured (`manuallyStart`/`manuallyStop`): daemon kill + start (the resubscribe starts again from the newest window: page rows and their layouts dropped, `load-earlier` back), bottom, wheel up to the button; after: the page must have landed (else the iteration measured a still table: failure). The newest window's own rows are never cold here: asked at the first commit, landed before XCUITest's first scroll. Always-run twin: `testAnEarlierPageLandsWhileScrollingAfterEachRestart`.
- iOS (#796, no script; any agent may run it: takes no screen): `TEST_RUNNER_PERCOLATOR_PERF=1 scripts/test.sh --ui-ios -only-testing:PercolatorCompanionUITests/SessionSwitchPerfUITests -derivedDataPath .build/perf-ios/DerivedData SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s ENABLE_DEBUG_DYLIB=NO`. Ten row taps at regular width (`debug.sizeClass`) between two sessions that ran the `.long` turn (`FixtureSpec.turnInEverySession`); `session.switch` + `switch.*` from the measured lines in the log. `ENABLE_DEBUG_DYLIB=NO` is required: a plain Debug build links the app into `<App>.debug.dylib`, whose StaticString signpost names the tools read as empty, so `XCTOSSignpostMetric` matches nothing and only the clock metric reports. The switch begins in the list binding's setter (`ShellView.pickingScene`), never an `onChange` (runs after the new views were made: their token is stale, no switch ends). Simulator numbers: compare runs on one Mac only.

## Transcript scroll under load (Mac)

- A pegged CPU makes the same main-thread work cost ~3x (3 ms a frame becomes ~10): at 120 Hz a scrolled frame must stay well under 3 ms on an idle Mac. Rows' painting is a small part; what cost most was SwiftUI rendered per frame.
- Hence the message strips (`TranscriptChromeOverlay`) stand while the person scrolls and are placed once it rests (`chromeScrolled`, 100 ms). A change to a hosting view's content mid-scroll also makes AppKit redo tooltips, tracking areas, the cursor (a synchronous WindowServer call) and the window's drag regions (a walk of every SwiftUI view). One `yes` per core and more, 453 rows: 58-63 to 118 frames/s, 455-492 to 11-13 missed frames in 8 s.
- Measure in the app, frontmost, started with `open` (main thread at priority 47; started from a shell it runs at 25 and starves under load). A benchmark that only draws the table misses all of this. XCTest's hitch metric has only ever read 0 here.
- Tried in the app without a measurable gain: row backgrounds as layers, spinners capped at 30 fps.

## Sidebar scroll (Mac, #1652)

- The update hints (`SidebarUpdateHints`) followed `SidebarScroll.visibleRows`, which changed per row that came and went: the window's hosting view updated, and AppKit answered with a window layout (~29 % of the main thread) and new drag regions (~25 %). Now `visibleRows` stands while the List scrolls and is measured once it rests (`SidebarScroll.scrollRest`). Nothing drawn in the window's hosting view may follow a scroll per frame.
- Demo sidebar (85 rows, most with news), optimized dev build, M5 Pro at 120 Hz, 2500 pt/s, before and after alternated, three runs each: 61-72 to 112-118 frames/s, main-thread CPU p50 11.5-14.1 to 6.7-8.7 ms a frame.
- What is left is SwiftUI building and laying out each row that comes into view (~7 ms a frame). The floor, plain one-line `Text` rows in the same `List`: 120 frames/s, 3.4 ms.
- No measurable gain once the hints stand (four alternated runs each): one AppKit probe for the List instead of two per row, rows reporting their frames only during a drag. Nor, before it, one run each: no tooltips, no context menus, no selection fill, no `TimelineView`s.
- One run says little: the same build read 70 and 117 minutes apart. Alternate the builds, several runs each.
- Working sessions (#1715, ADR 0075): the numbers above had none. Each upsert of a working session (up to ~13 a second) re-ran its List row, which read the session. 126 rows, 10 working with upserts every 75 ms, one optimized build holding both, List and table alternated, one run of three rounds each, the Mac busy with other builds throughout:

  | | List | Own table, drawn session rows |
  |---|---|---|
  | 10 working | 21-23 frames/s, 43-46 ms | 116-118 frames/s, 4.6-4.7 ms |
  | 10 working, one busy process per core | 25-27 frames/s, 38-40 ms | 119-120 frames/s, 3.9-4.3 ms |
  | none working | 110-117 frames/s, 7.3-8.4 ms | 118-120 frames/s, 4.2-4.7 ms |

  (ms = main-thread CPU p50 a frame.) The table's session rows read their session per row outside SwiftUI, so an upsert redraws one row and a scroll builds none. Nothing a session row reads may be read in `SidebarTable.updateNSView`.
- A hosted header is built again only when its row or `SidebarTable.hostedContext` changes: setting every header's `rootView` on each sidebar update (a switch makes several) added 5-14 ms to `session.switch`. Measured off screen: the four perf tests in the VM lane (`TEST_RUNNER_PERCOLATOR_PERF=1 scripts/test.sh --ui -only-testing:… ` with `perf.sh`'s build settings), this branch and its base alternated, medians of 10 switches: before the fix 57/65 and 38/48 ms against the base's 48/51 and 33/37 (one-turn/large); after it 23/26 and 19/24 against 23/30. VM numbers compare only with a base run beside them, never with #625's; the hitch metric reads 0 there too.

## Diff tab (Mac, #1653)

- Both hangs (switching sessions, a card scrolling in) were SwiftUI resolving, laying out and drawing whole files as one `Text` on the main thread, twice (plain, then highlighted); a switch did it for ~12 cards, most of them pushed off screen as the first ones grew.
- Two sessions of 120 changed files (12-380 changed lines), optimized dev build, M5 Pro, before and after alternated; idle 3 runs, one busy loop per core 2 runs. Stall = how late the main thread answers a ping sent every ms from another thread. Worst stall of a switch, median of 10: idle 405-547 to 108-116 ms, load 419-457 to 103-107 ms. Worst stall in 1200 scroll steps of 40 pt / 8 ms: idle 318-479 to 20-29 ms, load 325-357 to 18-25 ms.
- What is left: a scrolled block costs one frame of ~10-15 ms at that speed (~190 in 12 s); a switch between sessions whose diff never loaded still stalls 36-66 ms (the workspace, not the cards).

## Panel lists, boards, grids (Mac, #1654, #1673)

- The components, not `List` nor the panel's data. List: `PanelSubtitleLine` picked its fold with `ViewThatFits`, a whole line per fold tried: about 45 % of a row's cost as it came into view; no other part (date, count, icon, actions) showed above the noise. Board: columns weren't lazy, so SwiftUI updated all 400 cards on every scrolled frame. Now one `Layout` measuring each badge once, and a `LazyVStack` per column.
- App: 400 items (0-5 badges, count, date, icon, three actions), optimized dev build, 1461 x 993 pt panel, 2500 pt/s for 8 s on a 120 Hz screen, before and after alternated, three runs each, the Mac busy with other builds (load average 14-740): list 69-80 to 83-97 frames/s, main-thread CPU p95 18.6-27.7 to 13.0-13.5 ms a frame, frames over 16.7 ms 63-125 to 11-32; board 15-16 to 56-66 frames/s, p50 60-66 to 14-17 ms. Grid, unchanged (already lazy): 58-76 frames/s, p50 12-15 ms.
- What was left on boards and grids was spread out: building the tiles that come into view, SwiftUI's hover hit test and the window's structural regions after each scroll.
- `PanelScrollBenchmark` (PercolatorUI, opt-in, off-screen) splits a row's cost by part; `PanelShellScrollBenchmark` (`apps/mac/Tests`, `TEST_RUNNER_PERCOLATOR_BENCHMARK=1`) scrolls a panel in the whole off-screen window. Both print retired instructions (within 1 % from run to run on a busy Mac; CPU time swings 2x) and CPU per frame. Neither shows frames/s: a locked Mac gives a window no display-link ticks, and hover and structural regions cost nothing off-screen.

### At rest, one drawing (#1673)

- Cause left: building the views of what comes into view (a badge ~3.5 M instructions, a bare `Text` ~1.7 M; an empty `List` row 7.5 M, an empty grid tile ~3 M). A tile's modifiers together (hover, taps, menu, accessibility) cost ~0.6 M: moving them to the container gains nothing.
- Whole window (1720 x 1050, 400 items, 21 pt a frame, one busy loop per core, before and after alternated, medians of 6), before to after:

| | M instructions/frame | CPU mean, ms | CPU p95, ms |
|---|---|---|---|
| list | 12.8 to 7.7 | 2.50 to 1.83 | 7.0 to 4.3 |
| grid | 24.6 to 13.2 | 3.35 to 2.08 | 11.8 to 7.4 |
| board | 31.7 to 16.8 | 4.17 to 3.23 | 12.0 to 9.6 |

- App on a 120 Hz screen (same panel, 1453 x 959 pt, 2500 pt/s for 8 s, one busy loop per core, alternated, medians of 3): list 117.9 to 118.9 frames/s, main-thread CPU p95 7.8 to 5.7 ms a frame; grid 95.1 to 120.0, 16.9 to 6.5 ms, frames over 16.7 ms 5-44 to 0; board 105.6 to 119.9, 12.6 to 6.8 ms, 0-20 to 0-1.
- Each change taken out alone (package benchmark, M instructions per item): one drawing per item (`PanelDrawn`) list 25.1 to 15.7, grid 20.1 to 10.7, board 30.3 to 18.8; the board's reorder container around its `ScrollView` instead of inside 22.5 to 18.8 and the median frame 6.6 to 2.7 (inside, every built card updates on each scrolled frame, enabled or not); each list row one view (`PanelSingleView`) opens a 400-row list in 112 instead of 160 ms; one clock per panel instead of a `TimelineView` per date 32.4 to 30.3 on a board drawn as views; remembered tint colours ~0.5 a badge drawn as views, 0.1 a drawn item.
- In a `List`, a `Canvas` and an `.onHover` cost ~6 M a row each, as much as the row: the drawing is an `Image(size:renderer:)`, and rows have no hover.
- A narrow list (stacked rows) still draws views: 26.7 to 25.6.
- AppKit reference: recycled layer-backed cells drawing the same item once into a bitmap, no interaction. M instructions per item with CoreText / with `NSAttributedString` / drawing nothing: list 15.7 / 20.5 / 13.6, grid 12.6 / 18.2 / 8.4, board 21.2 / 26.5 / 14.0. A frame where nothing comes into view: 0.9, SwiftUI 2.0-3.0. Cells no cheaper than the drawn SwiftUI ones: a rewrite would gain 1-2 M a frame at most.
- Tables (#1567), package benchmark, off-screen: CPU per scrolled frame mean 2.7, p95 5.0-5.9 ms (list 1.8-2.0, 5.2-6.1), sideways 2.3 and 2.9. A resize step, M instructions: 86 with room for every
  title, 146 where titles shorten, 45 while only the columns are cut (list 41).
- What is left: a grid's tiles come into view a whole line at once, and a board's cards of all columns nearly so, so their p95 frame holds 4 to 7 of them.

### Resizing the region (#1676)

- `PanelResizeBenchmark` (PercolatorUI, opt-in, off-screen, 100 items, steps of 4 pt), M instructions a step, before to after: list 265
  to 65, narrow list (stacked rows, views then) 227 to 158, list 480 pt wide beside room for a detail 55 to 27, with its detail 63 to 35, board 72 to
  32, with a detail over it 105 to 74. Run it alone: instructions count the whole process.
- Cause: the width was state of the list and the board, so each step built every row and card again; rows then drew again,
  resolving every text, badge and date. For the list: no body runs again and nothing is resolved again 265 to 138, one drawing per
  part 138 to 65.
- That benchmark misses most of it. In the whole window on a 120 Hz screen (temporary code calling the side divider's own drag function per
  display-link tick, 500 pt/s, 100 items, an empty agent beside, optimized dev build, load average 13-42, `main` and branch alternated, medians of
  3), frames/s: list 12 to 26, with its detail 9 to 16, narrow list 22 to 31, board 29 to 57, with a detail 20 to 33. M instructions a
  frame: 496 to 189, 558 to 317, 364 to 162, 189 to 61, 269 to 106. Not 120 yet.
- Causes outside the items: the drag was `@State` of `SessionWorkspaceView` (toolbar and tab bars again per step); the composer kept
  its global frames in `@State` for the slash popover; panel hosts stored their width as state, so each step was two passes (now
  `Layout`s); a board with a detail started an animated scroll per step (now once the drag ends).
- With both regions empty the window holds 120 frames/s at 3 ms (6.8 M). An agent beside costs ~22 M, composer and transcript.
- Rows since those runs, same window stepped by a timer instead (no display ticks, so no frames/s: a locked Mac can run it), M instructions a step:
  list 120 to 104, with its detail 248 to 130, narrow 160 to 105. Stacked rows as drawings alone made the narrow list worse (204): drawing a
  cut text costs more than laying it out. Cut parts drawn every 16 pt of a drag, and a `Layout` placing the parts, are the gain.
  Resolving a badge's dynamic colour once, as a `Color.Resolved`, cost 23 M more.
  Scrolling the narrow list (`PanelScrollBenchmark` `narrow`): 25.7 to 16.2 M a row coming into view.
- After those, on screen again (120 Hz, the agent pane's composer shown, load average 5-8, `main` at 2514c59fc and branch alternated twice),
  frames/s: list 17 to 46, with its detail 22 to 48, narrow list 28 to 69, board 41 to 95, with a detail 30 to 59; with My issues' toolbar:
  list 16 to 44, narrow 26 to 56, list with a detail and its images 21 to 49.
- What is left, by leaving parts out (same runs): the composer's message field (list 47 to ~80, with its detail 48 to 72, narrow 69 to 86),
  the whole agent pane (list 97, with its detail 84, narrow 98, one row 114). No hot spot in our code: window layout, maybe twice a frame.
- Since those runs (#1696), same window stepped by a timer without Xcode's runtime checkers (they add ~5 %), beside a real conversation (82 rows, 3-5 in sight),
  main thread only, M instructions (M cycles) a step, `main` and branch alternated twice, steps of about 4 pt: list 126-134 to 95 (52-57 to 44),
  with its detail 167 to 116 (63 to 46), narrow 128 to 89 (48 to 33), board 89 to 76 (31 to 27), with a detail 138 to 117 (48 to 43). Whole process: list 162-171
  to 128, with its detail 211 to 154. Scrolling (`PanelScrollBenchmark`) no slower: 0 to 4 % fewer a row. 120 frames/s leaves about 37 M cycles at 4.4 GHz, before anything the display adds.
- On a 60 Hz screen (no 120 Hz one attached; load average 5-7, two runs of `main`, three of the branch, partly with the Mac locked), frames/s: list 51-54 to 58-59,
  with its detail 41-49 to 56-57, the rest at 60. Main thread ms a frame, median: list 11-12 to 8-9, with its detail 14-15 to 10-12, narrow 12-13 to 8-10,
  board 7-9 to 6-8, with a detail 11-13 to 9-11; 120 allows 8.3.
- At 120 Hz (load average 4-6, alternated, medians of 3), frames/s: list 55.5 to 62.1, with its detail 40.7 to 55.3, narrow and board 60 before and after, board with
  a detail 56.3 to 58.2. A frame that misses 8.3 ms waits for the next refresh, so 8.4 to 16.7 ms all give 60: main thread ms, median (slowest 5 %): list
  12.8 to 10.2 (23.5 to 16.4), with its detail 18.5 to 13.9 (37.2 to 20.0), narrow 15.2 to 11.4, board 10.9 to 9.9, with a detail 13.9 to 13.9 (18.0 to 16.8).
- Same screen, one run each, leaving out the conversation, or it and the composer, or the whole agent pane, frames/s: list 112, 120, 120; with its detail
  59, 111, 115; board with a detail 60, 119, 120. So the panels alone nearly hold 120: the conversation costs ~3.5 ms, the composer 1-2.5.
- A list's slow frames (~4 ms over the median, ~12 with its detail, with the agent pane left out too) come at the same widths on every pass: cause not found.
  The narrow list and the boards have none.
- Read cycles (`thread_selfcounts`), not CPU ms: a light step runs at a lower clock and takes as many ms as one twice as heavy.
- Causes: AppKit's overdraw (40 rows laid out a step for 18 visible: `PanelListOverdraw`, the largest part); a detail's texts wrapping each step
  (`PanelStepped`); the composer's field invalidating its height in the middle of a layout; a drawn cell's spare Copy buttons making their icon again.
- Then the conversation, the largest part left (list 56 M a step alone, ~39 M more beside it, most of it drawing the rows in sight): prompts, replies and
  thoughts now rewrap every 16 pt and between steps their cells only move, a reply's boxes as layers (`transcript-layout.md`, Divider drag steps). Whole process,
  M instructions a step of about 4 pt, one run each: list 128 to 75 (64 with no conversation), with its detail 154 to 108 (83). Rows drawn a step: 0.8 of the 3-4 in sight.
  Main thread of the boards: unchanged (76 to 76, with a detail 117 to 119), cause not looked into. A faster drag crosses more steps and saves less.
- With those steps at 120 Hz, still not 120 (load average 7-12 from other builds, so `main` slower than above; medians of three runs, two of `main`), frames/s: list
  48 to 58, with its detail 30 to 52, narrow 45 to 59, board 55 to 62, with a detail 38 to 45. Main thread ms, median: 14.9 to 12.3, 24.9 to 15.8, 19.2 to 14.2, 12.8 to 11.4,
  21.1 to 18.9. Not measured on an idle Mac.
- `drawsAsynchronously` changes nothing. AppKit sets a table cell's frame itself as its column resizes: a cell that must not redraw needs its own `frame` setter.
- What is left: the composer (~9 M) and `List`'s own layout (~47 M for 40 empty rows); tool rows and footers still draw every frame.

### A detail's sections (#1661)

- `PanelScrollBenchmark/scrollingADetailsSections` (off-screen, 640 pt wide, 20 pt a frame, main-thread CPU), entries all built at once against
  a `LazyVStack`. 30 Markdown comments: opening 178 to 32-37 ms, p95 frame 3.7-4.0 to 9.1-9.6 ms, worst 6.6 to 21 ms (31 ms the first time, before their Markdown is parsed). 400 entries without text: opening
  155-160 to 18-19 ms, median frame 9.2 to 1.7 M instructions, p95 3.3-3.8 to 2.7-3.2 ms.
- So up to 30 entries are built at once, more lazily (`PanelListRules.buildsLazily`). One drawing per entry doesn't fit: its text wraps, is selectable and has links.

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
| client | `session.switch` | interval | `SessionSwitchProbe`: begun by `SceneModel.selectedSessionID` set to another session; ended with the CA commit that draws the first update with rows of a `TranscriptTableCoordinator` made or retargeted to another agent (#793: `retarget` takes a new `SessionSwitchWatch`) since that begin (generation token; an update of the same agent never ends one), `SessionSwitchWatch.endWithCommit(of:)` (#785): macOS has no public commit handler and a completion block runs after the run-loop blocks queued before the commit ended (the update's chrome refresh, `onNextTurn`), so the update marks the scroll view for layout + display and queues a run-loop block AHEAD of its own, then sets a completion block at its end (`endAfterCommit`, inside the transaction its changes opened); update inside the commit (`updateNSView` in the hosting view's layout: the app's order) = that block finds the view laid out and drawn and ends the switch right after the commit, before `refreshChrome`; update before the commit = the view is still marked, the completion block ends it after the commit. Blocks queued by an earlier update in the same turn still run first. Dropped unended (never measured) past `maxDuration` 5 s (terminal tab, empty state: the transcript only comes with a later click/prompt) or on a newer begin. App-wide: another window's new or retargeted transcript can end it. Mac only. | |
| client | `switch.surface.body`, `switch.transcript.make`, `switch.transcript.fill` | interval | click to a phase of the same switch (#743): all begin with `session.switch` on its id, each ends once when a view made for that switch reaches its phase (`SessionSwitchProbe.mark`); a phase never reached, or a dropped switch, stays unended. `testLargeTranscriptRowSwitchLatencyMeasurement` measures them (one median each in `perf.sh`'s summary; step = difference of medians). Phases: `surface.body` first body of the `AgentSurfaceView` built for it or, kept (#794), first shown its agent (`SessionSwitchMarker`), `transcript.make` `TranscriptTable.makeNSView` or, for a kept table, the start of its retarget (`TranscriptTableCoordinator.retarget`), `transcript.fill` start of the coordinator's first update with rows since. Split of a switch: click → `surface.body` = workspace, sidebar, layout; → `transcript.make` = surface SwiftUI build down to the table; → `transcript.fill` = until the table's first update WITH rows (a warm agent: the same transaction as `makeNSView`; one whose rows aren't loaded yet: the snapshot's wait, not surface work); → interval end = table update (`transcript.update`) + display pass/commit (drawn cells' first draw: Time Profiler). Probe from `\.sessionSwitchProbe` (nil = `.shared`). | |
| client | `terminal.deliver` | interval | `TerminalSession` per output event on main (#642): replay/live split + handing to renderers (the parse is not in it) | bytes |
| client | `terminal.parse` | interval | `TerminalFeedQueue` per parse batch, off main (renderer's feed worker) | `replay`/`live` + bytes |
| client | `terminal.reattach` | event | `TerminalSession` attaching again | `overflow`/`inputDropped` (daemon notice), `streamEnded` (client ended it: past `byteCapacity` or a byte gap), `bind`, `restart` |
| client | `view.body` | event | body of `AgentSurfaceView`, `Composer`, `ComposerToolbar` (inside the composer, `.equatable()`: a keystroke doesn't re-run it; #638: all three count 0 while a reply streams; the transcript (with its task card) re-runs per publish) | `agent.surface`/`composer`/`statusbar`; Mac shell (#786, what a session switch re-runs): `workspace`, `tabbar`, `surface.body`, `agent.tab`, `agent.host` |
| client | `view.teardown` | event | a session switch's teardown (#786): `TranscriptTableCoordinator.dismantle`, `ComposerTextView.dismantleNSView`, `AgentTab.onDisappear` (none on an agent-to-agent switch since #794) | `transcript`/`composer`/`agent.tab` |
| transcript | `transcript.rows` | interval | `TranscriptBuilder.rows`, `IncrementalTranscript.rows` (one per publish) | |
| transcript | `transcript.update` | interval | `TranscriptTableCoordinator.update` | |
| transcript | `markdown.parse` | interval | `MarkdownBlockCache.parse` (one finished text, #629) | `main` (a transcript's first fill only; during a scroll = a bug) or `background` |
| daemon | `request` | interval | `DaemonServer` per general request: read → response sent, incl. the in-flight cap wait and the person-only gate (an approval wait shows as minutes); not hello/sub/terminal/stream requests | method |
| daemon | `state.write` | interval | `StateStore.write` | |
| daemon | `agent.subscribe` | interval | `DaemonServer.follow` (#648): subscribe (load from the store if evicted) to snapshot sent; time to first snapshot | |
| daemon | `session.upserted` | event | `StateStore.publishUpsert` | cause: `StateStore` method, or `updateSession`'s caller `<fileID> <function>`; `held` = a coalesced upsert going out (#630) |
| daemon | `git.spawn` | event | `ProcessRunner.spawn` after `Process.run` of a `git` executable (past `GitGate`; cancelled commands never count) | subcommand (`Git.subcommand`, past global options and their values) |
| daemon | `agent.frame` | event | `ConversationHub.publish` (each agent stream event) | |
| daemon | `agent.send` | event | `DaemonServer.forward` per stream frame sent to a connection; deltas merged behind a busy socket count once (#647), so for one agent with one follower, `agent.send` / `agent.frame` = frames per published event (both are unfiltered by agent: measure with a single streaming agent; N followers send N× the frames) | |

Rates (upserts/s by cause, git spawns/min, frames/s): count events in a trace, e.g. `xcrun xctrace record --template 'Logging' --attach percolatord --time-limit 60s --output x.trace` then `xcrun xctrace export --input x.trace --xpath '/trace-toc/run/data/table[@schema="os-signpost"]'`, or Instruments' os_signpost instrument filtered on the subsystem. Session switch / scroll in Instruments: the same subsystem on the app process.

A new hot path: add the name to `Perf.Name` + `PerfNamesTests` + this table.
