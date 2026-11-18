# Percolator — Agent Instructions

Percolator (codename): personal native agentic IDE. Per-Mac daemon `percolatord` owns projects, sessions (project root | git worktree), agents, terminals, git. macOS + iOS apps = thin clients over framed JSON protocol.

- Specs: `docs/superpowers/specs/2026-10-16-percolator-v1-design.md`, `.../2026-10-16-percolator-design-system.md`. `docs/superpowers/{specs,plans}` = frozen history: read only when an issue points there, never add files.
- Decisions (#389): routine issues = issue text + tests, no spec/plan file. Design-heavy work ends in decisions + sub-issues. Hard-to-reverse architectural decisions get an ADR in `docs/adr/` (`template.md`, index `README.md`, numbered, never rewritten, supersede with a new one). Everything else lives in the issue and AGENTS.md invariants. Commit messages and docs never cite plan/spec files.
- macOS 27+/iOS 27+. Swift 6.4, Swift 6 mode, complete strict concurrency, zero warnings.

## Doc rules (read before editing any AGENTS.md)

- Audience = agents only. Max density: facts, ids, invariants, numbers, rationale only when it prevents a wrong change. No prose padding, decoration, intros, recaps, tutorials, history narration.
- Root holds only cross-cutting rules + the index (loaded every turn). Area notes go in the AGENTS.md of the dir that owns the code; create one if absent.
- Nested AGENTS.md load only via a sibling `CLAUDE.md` containing exactly `@AGENTS.md` (no content in CLAUDE.md). Create the stub with each new AGENTS.md; inside a SwiftPM target's sources also list both in its `exclude:`, in an app folder's `membership-exceptions`.
- Two tiers (#498): AGENTS.md (auto-loaded) = invariants, ids, limits, "a new X needs: …" checklists: what prevents a wrong change on EVERY visit to the dir. How-it-works (sequences, state machines, private-API paths, exact numbers) = `docs/internals/<area>.md`, never auto-loaded, linked from the area AGENTS.md by a "Read … before changing <triggers>" line; read it when your change hits a trigger. Delete what code, types or tests already say.
- Budget (`AgentsDocSizeGuardTests`): root ≤ 12 KB, each AGENTS.md ≤ 20 KB, root + ancestors + file ≤ 32 KB (what loads together). No total cap: areas load independently. Over budget = move how-it-works to internals or cut, never raise a limit. Internals unbudgeted.
- Update the owning file (AGENTS.md or internals) in the same change that alters the documented behavior. Delete notes made false; don't append contradictions.
- Index (read the one for the dir you touch):
  - `apps/mac/` Mac app, menu bar helper, hosts/remote/settings/sidebar UI; `apps/mac/UITests/` UI-test run policy + harness
  - `apps/ios/` iOS app (ADR 0002): flavors, App Group/keychain, adaptive layout, iOS UI-test lane
  - `scripts/` test.sh lanes/caps, xcslot shim, verify scope, run.sh
  - `packages/PercolatorUI/` transcript, message actions, composer/slash, status bar, capability-driven UI, motion
  - `packages/PercolatorClient/` DaemonStore, Hosts, per-session models + topics
  - `packages/PercolatorProtocol/` wire, Noise
  - `packages/PercolatorSlots/` `xcslot` build/test slot queue store, admission, watchdog
  - `packages/PercolatorCore/Sources/PercolatorCore/` `Remote/`, `Agents/` (+`Providers/Codex/`, `Attachments/`; fixtures), `Config/` (layers, trust gate, file editor, watcher), `Git/` (live `Session.git`), `Diff/`, `Sessions/` (unread), `Accounts/`, `Terminals/`, `MenuBar/`, `Files/` (Full Disk Access), `LinkPreviews/`, `Slots/`, `Icons/`, `Ports/`, `Notifications/`, `Person/`, `Browser/` (`BrowserHostClient`, `UnixSocketHostLauncher`), `Simulators/`
  - `packages/PercolatorCore/Sources/PercolatorMCPKit/` `percolator-mcp` (agent browser, simulator, workspace tools MCP server, stdio)
  - `helpers/browser-host/` CEF browser host (only non-Swift code: Obj-C++/C++20), build/sign/fetch scripts `scripts/browser-host/`
  - `packages/PercolatorCore/Sources/PercolatorSimWorkerKit/` `percolator-sim-worker` (per-simulator worker, embedded in `Contents/Helpers`)

## Build & Test

```bash
scripts/test.sh 2>&1 | xcsift -f toon -E                      # all packages + browser host (done.md lane `all`); check the exit code (xcsift can't parse C++)
scripts/test.sh PercolatorCore --filter Config 2>&1 | xcsift -f toon -E   # one package, optionally filtered
scripts/test.sh --host            # browser host C++ tests only; plain text, not xcsift: read `<suite>: N checks, M failures` + exit code
scripts/affected-packages.sh   # verify lanes; a package lane = diff-coverage.sh <Pkg> (exit 1 uncovered, 2 failed)
swift build --package-path packages/PercolatorCore && swift run --package-path packages/PercolatorCore percolatord   # also builds percolator-pty-helper (terminals need it next to percolatord)
scripts/build.sh [--release] [--ios]   # Mac app; --ios: iOS app (simulator)
scripts/test.sh --mac|--ios       # unit tests hosted by the Debug app (iOS: apps/ios/AGENTS.md)
scripts/test.sh --ui-ios          # iOS UI tests (apps/ios/AGENTS.md)
scripts/test.sh --ui              # UI tests: apps/mac/UITests/AGENTS.md
scripts/release.sh [--version <v>] [--publish]   # apps/mac/AGENTS.md Release, docs/releasing.md
```

- Queue: `test.sh`, `build.sh`, `test-vm.sh` run through `scripts/xcslot` = machine-wide slots shared by all worktrees (`scripts/xcslot status`). A queued command may wait: background it with a fallback `until` loop/Monitor; never end a turn on its notification alone. Exit 75 = queue full past `XCSLOT_MAX_WAIT`: retry later or ask. Exit 124 = xcslot killed a hung/over-long command (default 60 min run / 10 min idle): test.sh prints the newest hang report: report the hung test, never retry blindly. Caps/env: `scripts/AGENTS.md`, `docs/internals/xcslot.md`.
- UI tests: never `xcodebuild` directly, never set `PERCOLATOR_UI`/`PERCOLATOR_ALLOW_LOCAL`, never start the local (screen-taking) lane on your own where the VM lane exists. Read `apps/mac/UITests/AGENTS.md` before any `--ui` run.
- Debug state `~/.percolator-dev`, Release `~/.percolator` (`PercolatorHome`); `PERCOLATOR_HOME` overrides; never shared.
- Lint: SwiftLintBuildToolPlugin on every package target incl. tests and the Mac and iOS app targets. Fix a finding or disable the rule (config/inline) with a reason. `swift build` shows only plugin errors; warnings: `scripts/build.sh`. Config layout, app test targets, plain `swiftlint` runs: `scripts/AGENTS.md` Lint.

## Layout (one-way deps, `LayeringGuardTests` enforces)

- `PercolatorProtocol`: wire models, envelopes, frame codec, transport, Noise. No deps.
- `PercolatorSlots`: library `Slots` + `xcslot` CLI. No deps; only Core may depend on it.
- `PercolatorCore`: daemon logic + `percolatord`. Deps: Protocol, Slots. `percolator-mcp`, `percolator-ui-harness` (+ their kits) = daemon clients: Protocol + Client only, never Core. `PercolatorSimWorkerKit` (+`percolator-sim-worker`): Apple frameworks only, no Percolator module; Core never imports it (only `PercolatorCoreTests`).
- `PercolatorClient`: connection, `DaemonStore`, `TrustCenter`, `AgentSession` (+`TasksModel`, shared per agent via `AgentSessionRegistry`). Deps: Protocol only. Core and Client never depend on each other (Core tests may use Client).
- `PercolatorUI`: tokens + components both apps use; each AppKit host has a UIKit twin or is macOS-only. Deps: Client. Third-party (swift-markdown, SwiftTreeSitter, grammars, SwiftTerm) only here (Sparkle: Mac app only).
- `apps/mac` (app, menu bar helper, `Shared`), `apps/ios`: Deps Protocol, Client, UI; never Core/Slots. Platform-free app logic lives in Client/UI; apps are thin shells.
- `tools/ProjectFormatCheck` (ADR 0011): app project guard; sole third-party dep outside UI.

## Rules

- Bash in a worktree session: one plain command per call, literal args. Guard refuses `rtk` commands with runtime-computed args (globs like `DerivedData/Percolator-*`, `$(…)`, `$VAR`) and long `;`/`|` chains. Resolve a path in one call (`xcodebuild -showBuildSettings`), use the literal next.
- Swift Testing only (`@Test`, `#expect`); each test in the lowest package that can host it.
- Test executables (fake CLIs, scripts, app bundles): never write a fresh one per test; Gatekeeper scans each new file and a backlog hangs runs (`scripts/AGENTS.md` Gatekeeper, `FakeExecutable`).
- Time limits (#371, `SuiteTimeLimitGuardTests`): every `@Suite` (and top-level `@Test`; a type holding `@Test`s needs `@Suite`) carries `.timeLimit(...)`, default `.minutes(1)`; shortest applying limit wins, so a suite's ≥ every limit inside it (env-gated real-device/benchmark suites `.minutes(5)`+). Past the limit the task is cancelled; the run ends only once awaited work observes cancellation. Not cancellable (still hang): `await` on an unstructured `Task`'s `.value` (use `untilCancelled`), a continuation without a cancellation handler, a loop around `try? await sleep` (use `waitFor`), synchronous blocking (locks, semaphores, `waitUntilExit`, blocking `waitpid`: Core tests use `TestProcess.run`/`reapChild`). Loop, process-wait, `wait…`-helper continuation: `CancellableWaitGuardTests` (#461, #480, #496). Uncancellable fake: Client `pauseIgnoringCancellation`. No blocking file/process work on the cooperative pool. Backstop: xcslot exit 124.
- Time-based tests: production code with sleeps/timeouts/graces takes `any Clock<Duration>` (default `ContinuousClock()`); tests inject `ManualClock` (a copy per test `Support`, identical per `ManualClockSyncTests`: edit all). Pattern: `await clock.waitForSleepers(n)`, assert `sleeperCount`, `advance(by:)`; pair every wait with an advance (else it fails at `.timeLimit`); never real sleeps for logic. Model: `SimulatorWarmGraceTests`.
- No wall-clock waits in unit tests (#774, `WallClockWaitGuardTests`): poll = `waitFor`, negative = `staysFalse(for:)`, elapsed bound >= `TestTiming.prompt` (`TestTiming.swift`).
- Only the daemon touches git, processes, PTYs, filesystem. Exceptions (`apps/mac/AGENTS.md`): Mac app reads a local cached full-res screenshot, stats This Mac preview files.
- IDs host-qualified (`QualifiedID<Tag>`, wire `"host:local"`).
- Persisted/wire models: new fields optional (or `decodeIfPresent` + default). Bump `StateStore.schemaVersion` only for changes older daemons can't read.
- `ProtocolVersion`: peers must match exactly. Bump `ProtocolVersion.current` (now 104) on ANY wire addition (request method, result kind, event name, envelope type, agent event type, error code, data-frame layout, field on existing message); `WireSurfaceTests` pins each version's surface.
- Layout: daemon owns each session's layout, changed only via `layout.apply` (no whole-layout writes). Tab selection, window frames, sidebar state per client (`ClientSceneState`).
- Remote session streams need `sub session:<id>` (`Remote/AGENTS.md`); client models hold it via `SessionTopic`, never `sub` by hand (`packages/PercolatorClient/AGENTS.md`).
- Commits: `type: description (#issue)` (feat, fix, chore, refactor, test, docs, build). Push to `main` on hsousa/percolator as work lands.
- Issues: GitHub `hsousa/percolator`, create with `/ptr:create-issue`. Labels: type (`feature`,`bug`,`scaffolding`,`design`), priority (`P1-high`,`P2-medium`,`P3-low`), `area:*`; `epic` holds sub-issues; milestone `v1`.
- Board: Percolator (https://github.com/users/hsousa/projects/3, `PVT_kwHOAB-B8s4BnzZj`, needs `project` scope). New issues → Todo (board workflow); `/ptr:issue` → In Progress; `/ptr:done` → Done; Cancelled by hand: `gh project item-edit` Status field `PVTSSF_lAHOAB-B8s4BnzZjzhmWVLU` option `29603e5f`. Priority/Type board fields unused (labels carry them).

## Context hygiene

- Read ranges (offset/limit) or Grep; no whole-file dumps of Swift files >200 lines.
- Work inline by default: main-thread context is cached, a subagent starts cold. Subagent only for parallel work on disjoint files or a broad read-only sweep whose detail you won't need; always pass `model`. Builds/tests run inline through xcsift; never paste raw logs.
- Context >250k: finish the current step, report state, suggest a fresh session.
