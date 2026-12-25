# scripts

## test.sh and test-package.sh
- Lanes: each package (`packages/<name>`, else `tools/<name>`: `ProjectFormatCheck`, ADR 0011; `<pkg> --build` = build only, no other args), `BrowserHost` (`--host` = `browser-host/test.sh`), `--mac`, `--ios` (`-destination platform=iOS Simulator,name=$PERCOLATOR_IOS_DEVICE_TYPE` (`iPhone 17`): the shim swaps in this checkout's private simulator), `--ui-ios` (same, harness), `--ui`. Each app lane = ONE `xcodebuild test`, default `-only-testing` dropped when the caller scopes. Exit 75 stops; 124 wins over 1. Run caps: `XCSLOT_MAX_RUN` per command (no per-lane knobs); hang reports: `xcslot.md` Watchdog.
- Protocol/Client/UI lanes also build `generic/platform=iOS` after `swift test` (DerivedData `<scratch>/ios-derived-data`, never Xcode's shared one: two lanes of one package would collide, #815); failure fails the run; skipped for `--filter`/`--skip` (diff-coverage's flags keep it) and after a 75/124.
- `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=64` exported by `test-package.sh` (PercolatorCore: 16, #1331: at 64 a full run stalled whole-process and timed out 1-6 daemon tests in ~3 of 7 runs; 16 passed 4/4 at load 24-60, 32 passed 3/4, a full run takes ~220-280 s instead of ~165; PercolatorUI: 8, #1543: its hosted tests share the main actor, so every wait queues behind the other places' turns; at 64 a wait resumed 0.3-2 s late and transcript tests hit their limit, 8 passed at load 33-162 and a run takes as long as at 16. A test that holds the main actor for long delays all of them: suspend between rows, no `colorAt` over whole pictures; caller's value wins; `tests/test-queue-wiring.sh`) (#588): uncapped, Swift Testing starts every test at once and a `.timeLimit` counts its wait for a cooperative thread, so a whole Core run failed ~1500 tests on time. A test's printed duration still includes queueing; its limit doesn't. The shim fails a `swift test` 0 without a summary.
- Unqueued (no shims on PATH: CI, bare shell): runs go on the shared simulator of the named type. `xcslot` is on PATH via the shims dir's launcher; this checkout's own build: `checkout-xcslot.sh` (prints path; tests and the bench use it). `--host` uses `xcslot run` (no shim queues clang), `gc.sh` reads `status --json`, `xcslot-bench.sh` benchmarks xcslot itself.
- `PERCOLATOR_TEST_ROOT=/tmp/pt-XXXXXX` per package run (Core `TestRoot`: `TempDir`, fake executables); after the run however it ended (also Ctrl-C/TERM), `reap-test-root.sh` SIGKILLs every process whose argv or cwd is under it plus its process group, then removes it (#462; `tests/test-reap-test-root.sh`). Outside test.sh `TestRoot` = `/tmp/pct-<pid>`, removed at exit; dead-pid roots swept next run (#607).

## Verify scope (#604): affected-packages.sh
`[--base <ref> | --range <a>..<b> | -- <paths> | --rebase <a>..<b>]` maps changed paths to lanes per the layering:
- Protocol `Sources`/`Tests` -> Protocol+Core+Client + build-only `build:PercolatorUI` (`test.sh PercolatorUI --build`: `swift build --build-tests` + iOS build) + `build:--ios` (`build.sh --ios`) + `build:--mac` (`build.sh`), each dropped when its full lane is hit (#753, #838).
- Other Protocol files, `packages/*.yml`, `.swiftlint.yml` -> `all` + apps. Slots -> Slots+Core (+ Core/Slots `Package.swift` + `build:--mac`: embed-daemon.sh builds their products). Client -> Client+Core+UI+apps. UI -> UI+apps. `packages/X/Package.resolved` -> X only. `apps/*/…xcodeproj`, workspace -> ProjectFormatCheck. Browser host -> `--host` (`scripts/browser-host/X` + tests naming it). `apps/mac/Scripts` -> `--mac`+Core. `scripts/X` -> `tests/test-*.sh` naming `../X` or `scripts/X`. `website/`, `release-notes/`, `website.sh` -> `--website` only (#1179). Any `AGENTS.md`/`CLAUDE.md` -> nothing (#790).
- `guards` lane (`--guards-filter`: Protocol's repo-wide guard suites + Protocol suites reading files outside the package) for any `AGENTS.md`, `.gitignore` or path under `packages/`, `apps/`, `tools/`, `helpers/`; a guard reading more widens that case (#838).
- `--rebase` (queue-verify.sh with a verified base) = lanes both main's new commits and the branch reach (build and full lane = one lane, `all` = everything); full only where both touched the dir, else `build:<pkg>`/`build:--mac`/`build:--ios`; nothing shared = nothing.
- Failing git = exit 2, never an empty lane list.
- `verified-tree.sh record|check|base`: content hash of the working tree (minus `release-notes/`) + merge-base, per worktree in `git rev-parse --git-path ptr-verified`. `queue-verify.sh` honours it in a session, never in the queue. Lane -> command: `queue-verify.sh`, `.claude/commands/ptr/issue.md` Verify.

## queue-verify.sh, queue-landed.sh (#1594, ADR 0061)
The merge queue's two commands (`.percolator.json` `mergeQueue`), also what `/ptr:done` runs in the session and by hand. Rules: the scripts' headers.
- `queue-verify.sh` keeps its own evidence checks and rerun although the shims have them (#1602): the shims are the installed Percolator's, maybe older than the branch. Dropping them (#1606) needs an installed xcslot with `XCSLOT_TEST_REPORT` (`docs/internals/xcslot.md`), whose missing line is a failure.
- The queue reads the config from the target branch and runs the scripts from the rebased one: a change to a script counts for the submission that brings it, a change to the config only once it landed and the person approved the new text. Keep the commands' names and change the scripts.
- Lane results: `ptr-verify/<tree>-<toolchain>/<lane>` in `$PERCOLATOR_QUEUE_CACHE` (#1603, ADR 0064), so the queue counts only its own passes. In a session, for main alone (empty variable; stored passes ignored) and under a Percolator without the variable (26.6 beta 9): in the common git dir, shared by all worktrees. Not in the queue's worktree: it is reset per entry and may be replaced. `flakes.log` beside them lists flaky suites.
- Evidence, measured with Xcode 27.3 / Swift 6.4: `swift test --filter <no match>` and `xcodebuild -only-testing:<no match>` exit 0. `--event-stream-output-path` appends one runStarted…runEnded per test target, a crashed target has no runEnded, and issues outside any test have no `testID`. A result bundle marks every test that was running at a crash as failed with "Crash: …". `swift test` failing hides nothing of the iOS build after it, but the lane's exit code does: the rerun ends with `test.sh <pkg> --build`.
- Warnings only show when a file compiles, so a cold build lists all of the repo's and a warm one the changed files'. The script touches the files that warned, so the next run compiles them again; what an earlier `build.sh` alone showed stays unseen until the queue builds.
- Stall rule: the queue ends a command after 30 min without output unless xcslot has a ticket, waiting or running, whose worktree is the queue's. Builds and tests always have one, also while they wait. `xcslot` gives up after `XCSLOT_MAX_WAIT` (60 min): exit 75, the queue tries again.
- `queue-landed.sh`: marks in `<common git dir>/ptr-landed/`.

## Gatekeeper (#460)
macOS scans every NEW executable inode (syspolicyd, online notarization check, ~0.2 s, serialized); under thousands per minute some never answer and the process sits at `_dyld_start`. Developer Tools access does NOT skip it. Hard links/symlinks reuse the first scan; copies and clones don't. Tests: `FakeExecutable.install` (`installOwn` when a test chmods/touches it; `installSymlink` for an app-bundle executable many concurrent tests link: `link(2)` of such a master intermittently fails EPERM, #507); never clone/copy an app bundle to run it (hard-link).

## Test ports (#776, #777)
- Never find a "free" port and bind later; never probe a freed port to show a release. Bind port 0, read the bound port. A configured port number goes through a fake that really binds 0 (Core `MadeListeners.onLoopback`, `FakeListener.configuredPort`); "released" = `FakeListener.isReleased`; "port taken" = a listener the test holds, or a fake whose binds throw (`.unbindable`).
- Spawned daemon/server gets port 0 and reports what it bound: harness daemons DEBUG `PERCOLATOR_REMOTE_ANY_PORT=1` (never `"port": 0` in config: refused at load, #780; bound port from `remote.status` `listening`); in-process Core daemons `Daemon(remoteAnyPort: true)`; `FixtureHTTPServer.start`; a scripted server writes a port file.
- "Nothing listens there" = loopback port 1 (`refusingPort`: below the ephemeral range, root-only to bind; a port held without `listen()` times out on macOS).
- Exception: `TestDaemon.pinRemotePort` (a RESTARTED harness daemon rebinds the port the app knows; that start omits the knob).

## Signalled fakes (#775, #772)
Helpers: browser `Rig.ignoringTerm()` (trap before its pid file), `FakeClaude` `#touch NAME` + `reached(NAME)`. A pid file written before the `trap` is not readiness (TERM lands first under load).

## perf.sh (#626, #767)
Person only, local screen: perf UI suites in an optimized Debug build, summary by `perf-summary.sh`; `--trace` = the large row switch alone under xctrace Time Profiler + signpost. See `perf.md`. Test `tests/test-perf.sh`.

## xcslot-bench.sh (#683, #686)
Person only, 1-2 h, holds the whole xcode queue at weight 64: N=1..4 concurrent copies of Core clean/incr build, Core/UI whole test runs (+ width 64/N variant), Snout clean/incr build, each via `xcslot run` on a private store (budget N). `--qos utility,default` = one batch per QoS, perl latency probe beside each (p50/p99). Summary from `history/runs.jsonl` + `vm_stat` swap-ins; `--summary DIR` reprints. Results: `xcslot.md` Budget data. Test `tests/test-xcslot-bench.sh` (`--jobs-file`).

## Disk (#798, #807)
- Daemon prunes every checkout it manages per root `.percolator.json` `disk.disposable` (ADR 0017: VM results/perf runs past `retention.sh`'s default keep, `.build/bench/*/work` > 1 day, Mac release builds `build/release/<v>` but the newest 2, `{packages,tools}/*/.build/coverage` untouched 3 days, `index-build`/`diff-coverage` 14 days; only git-ignored paths).
- A script writing per-run output prunes it itself after each run (`retention.sh`, sourced by `perf.sh`; `stale_*` lists, `prune_stale`; knobs + `RETENTION_*_DEFAULT` there). A writer outside the real xcslot queue or with overlapping runs marks its folder `.running` (live pid; bench `work/`).
- `gc.sh [--dry-run] [--days N]` = only what the daemon doesn't cover, machine-wide (DerivedData untouched for `--days`, `ptr-*` simulator caches + unavailable sims, pulled Tart images; exit 75 while any xcslot ticket is held; never during a golden image rebuild); `--worktree` = `/ptr:done`'s coverage-profile delete (75 only on this worktree's tickets); never other worktrees' files.
- Never disposable: plain package build, `.build/vm-derived`, `.build/perf/DerivedData`, a coverage build touched within 3 days or an index within 14 (cold build = minutes). `coverage` can't share the plain build folder (#604). Private simulators expire in the daemon (Core `Disk/AGENTS.md`). Tests `tests/test-gc.sh`, Core `Disk/RepoDisposableRulesTests`.

## capture-marketing.sh (#1185)
Mac suite needs an xcslot with `XCSLOT_VM_DISPLAY` (refuses any screen but 2880x1800); iPhone 9:41/appearance only via the harness `look` route, never `simctl booted` (unbooted, it hits another checkout's simulator). Test `tests/test-capture-marketing.sh`. See `ui-tests.md` Marketing captures.

## demo-sidebar.sh (#894)
Debug app on throwaway home `/tmp/percolator-demo` with a sample sidebar (`DemoSidebarSeed`, DEBUG `percolatord` + `PERCOLATOR_DEMO_SIDEBAR=1`, app `-SkipDaemonRegistration`). `DemoSidebarSeedTests` pins glyph/rollup coverage.

## run.sh, remove-stale-pbxproj.sh
- `run.sh [--release] [build.sh args]`: queued build, resolve `BUILT_PRODUCTS_DIR` via `-showBuildSettings` (DerivedData differs per worktree), quit a running copy of that flavor (any checkout), open the new build.
- `remove-stale-pbxproj.sh` (run first by build/test/release.sh): deletes an untracked XcodeGen `project.pbxproj` beside `project.xcproj` (pre-ADR 0011 checkouts; with both xcodebuild fails "Unable to read project"). Test `tests/test-remove-stale-pbxproj.sh`.

## diff-coverage.sh <pkg>
Changed lines vs merge-base `origin/main` incl. working tree; full instrumented package run via `-Xswiftc` in its own scratch `<pkg>/.build/coverage` (sharing `.build` rebuilt both ways, #604); lcov merge + export unqueued (peak RSS < 100 MB, #411), each killed past `PERCOLATOR_COVERAGE_EXPORT_CAP` s (600; own process groups) -> exit 2. Empty/truncated raw profiles (child SIGKILLed mid-write) are dropped and named, never void the merge (`--failure-mode=all`; none valid -> exit 2, #1094). A `*.profraw` left in the worktree outside `.build` (child without `LLVM_PROFILE_FILE`; gitignored) -> named, exit 2, also when tests failed (#468); tests give child envs `CoverageEnvironment` (Core `Tests/Support`; `TestProcess.run`). Test `tests/test-diff-coverage.sh`. `swift test --enable-code-coverage` refused by test.sh: SwiftPM's JSON export of PercolatorUI passes 5 GB in 3 s.

## Lint
One config root `.swiftlint.yml`, symlinked at each package root and app dir; tests use `packages/swiftlint-tests.yml` (symlinked in each test dir, a `membership-exceptions` entry in the app's `project.xcproj`). App test targets run no lint plugin: from the app dir run `<plugin swiftlint> lint Sources Tests [UITests]`. Package warnings without a full build: `.build/artifacts/swiftlintplugins/.../swiftlint lint Sources Tests` from a package root.

## dsyms, release (#720, #207, #1145)
- `dsyms collect|fetch` (`docs/releasing.md` dSYMs): release.sh calls `collect`, uploads the zip as an asset of the `mac/<v>` release; `fetch` finds the release holding `Percolator-<N>.dSYMs.zip`. Kept zips `build/dsyms`.
- Sparkle deltas: release.sh fetches the last 3 published `mac/*` zips into `build/release/archives` (digest-checked cache) before the build; `*.delta`s are assets of the new release.
- GitHub calls (retry, asset digests, resumable upload) live in `github-release.sh` (sourced by both).
- No `-debug-prefix-map` (a `$HOME` map hides DerivedData's module files from dsymutil).
- Tests `tests/test-dsyms.sh`, `tests/test-release.sh` (stub gh answering `--jq` with `/usr/bin/jq`).
