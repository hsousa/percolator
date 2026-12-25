# scripts

## test.sh and test-package.sh
- Lanes: each package (`packages/<name>`, else `tools/<name>`: `ProjectFormatCheck`, ADR 0011; `<pkg> --build` = build only, no other args), `BrowserHost` (`--host` = `browser-host/test.sh`), `--mac`, `--ios` (`-destination platform=iOS Simulator,name=$PERCOLATOR_IOS_DEVICE_TYPE` (`iPhone 17`): the shim swaps in this checkout's private simulator), `--ui-ios` (same, harness), `--ui`. Each app lane = ONE `xcodebuild test`, default `-only-testing` dropped when the caller scopes. Exit 75 stops; 124 wins over 1. Run caps: `XCSLOT_MAX_RUN` per command (no per-lane knobs); hang reports: `xcslot.md` Watchdog.
- Protocol/Client/UI lanes also build `generic/platform=iOS` after `swift test` (DerivedData `<scratch>/ios-derived-data`, never Xcode's shared one: two lanes of one package would collide, #815); failure fails the run; skipped for `--filter`/`--skip` (diff-coverage's flags keep it) and after a 75/124.
- `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=64` exported by `test-package.sh` (PercolatorCore: 16, #1331: at 64 a full run stalled whole-process and timed out 1-6 daemon tests in ~3 of 7 runs; 16 passed 4/4 at load 24-60, 32 passed 3/4, a full run takes ~220-280 s instead of ~165; PercolatorUI: 8, #1543: its hosted tests share the main actor, so every wait queues behind the other places' turns; at 64 a wait resumed 0.3-2 s late and transcript tests hit their limit, 8 passed at load 33-162 and a run takes as long as at 16. A test that holds the main actor for long delays all of them: suspend between rows, no `colorAt` over whole pictures; caller's value wins; `tests/test-queue-wiring.sh`) (#588): uncapped, Swift Testing starts every test at once and a `.timeLimit` counts its wait for a cooperative thread, so a whole Core run failed ~1500 tests on time. A test's printed duration still includes queueing; its limit doesn't. The shim fails a `swift test` 0 without a summary.
- Unqueued (no shims on PATH: CI, bare shell): runs go on the shared simulator of the named type. `xcslot` is on PATH via the shims dir's launcher; this checkout's own build: `checkout-xcslot.sh` (prints path; tests and the bench use it). `--host` uses `xcslot run` (no shim queues clang), `integrate-lock.sh` needs xcslot (acquire exits 1 without), `gc.sh` reads `status --json`, `xcslot-bench.sh` benchmarks xcslot itself.
- `PERCOLATOR_TEST_ROOT=/tmp/pt-XXXXXX` per package run (Core `TestRoot`: `TempDir`, fake executables); after the run however it ended (also Ctrl-C/TERM), `reap-test-root.sh` SIGKILLs every process whose argv or cwd is under it plus its process group, then removes it (#462; `tests/test-reap-test-root.sh`). Outside test.sh `TestRoot` = `/tmp/pct-<pid>`, removed at exit; dead-pid roots swept next run (#607).

## Verify scope (#604): affected-packages.sh
`[--base <ref> | --range <a>..<b> | -- <paths> | --rebase <a>..<b>]` maps changed paths to lanes per the layering:
- Protocol `Sources`/`Tests` -> Protocol+Core+Client + build-only `build:PercolatorUI` (`test.sh PercolatorUI --build`: `swift build --build-tests` + iOS build) + `build:--ios` (`build.sh --ios`) + `build:--mac` (`build.sh`), each dropped when its full lane is hit (#753, #838).
- Other Protocol files, `packages/*.yml`, `.swiftlint.yml` -> `all` + apps. Slots -> Slots+Core (+ Core/Slots `Package.swift` + `build:--mac`: embed-daemon.sh builds their products). Client -> Client+Core+UI+apps. UI -> UI+apps. `packages/X/Package.resolved` -> X only. `apps/*/…xcodeproj`, workspace -> ProjectFormatCheck. Browser host -> `--host` (`scripts/browser-host/X` + tests naming it). `apps/mac/Scripts` -> `--mac`+Core. `scripts/X` -> `tests/test-*.sh` naming `../X` or `scripts/X`. `website/`, `release-notes/`, `website.sh` -> `--website` only (#1179). Any `AGENTS.md`/`CLAUDE.md` -> nothing (#790).
- `guards` lane (`--guards-filter`: Protocol's repo-wide guard suites + Protocol suites reading files outside the package) for any `AGENTS.md`, `.gitignore` or path under `packages/`, `apps/`, `tools/`, `helpers/`; a guard reading more widens that case (#838).
- `--rebase` (/ptr:done after its rebase) = lanes both main's new commits and the branch reach (build and full lane = one lane, `all` = everything); full only where both touched the dir, else `build:<pkg>`/`build:--mac`/`build:--ios`; nothing shared = nothing.
- Failing git = exit 2, never an empty lane list.
- `verified-tree.sh record|check|base`: content hash of the working tree (minus `release-notes/`) + merge-base, per worktree in `git rev-parse --git-path ptr-verified`. Lane -> command: `.claude/commands/ptr/issue.md` Verify, `done.md` Verify.

## integrate-lock.sh (#838, #906)
`acquire|wait|release|status`. /ptr:done's machine-wide lock around the last fetch, rebase, delta verify and push (it catches up and verifies before acquiring and while waiting, #1589) = a ticket in pool `integrate` (budget 1, label `integrate`), held by a detached (fork+setsid) `launch` -> `xcslot run` -> `hold` chain. `wait`: silent attach to a running acquire, 0 held / 75 not held or `XCSLOT_MAX_WAIT` (here default 3h for `acquire` and `wait`, xcslot's own is 60m; on 75 /ptr:done rejoins). `status` exit 0 = held. Ends on release, when its owner dies (`PERCOLATOR_INTEGRATE_OWNER`, default nearest non-shell/wrapper ancestor; pid + start time), when its xcslot dies (hold polls its parent), or at `PERCOLATOR_INTEGRATE_MAX_HOLD` (60m; idle off). Passes `--prioritize-worktree` (#1561: the holder's queued checks go first) when the xcslot's usage names it (an installed app may be older than the checkout). State `git rev-parse --git-path ptr-integrate`. Test `tests/test-integrate-lock.sh`.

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
