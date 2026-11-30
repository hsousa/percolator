# Percolator — Agent Instructions

Percolator (codename): personal native agentic IDE. Per-Mac daemon `percolatord` owns projects, sessions (project root | git worktree), agents, terminals, git. macOS + iOS apps = thin clients over framed JSON protocol.

- Specs: `docs/superpowers/specs/2026-10-16-percolator-v1-design.md`, `.../2026-10-16-percolator-design-system.md`. `docs/superpowers/{specs,plans}` = frozen history: read only when an issue points there, never add files.
- Decisions (#389): routine issues = issue text + tests, no spec/plan file. Design-heavy work ends in decisions + sub-issues. Hard-to-reverse architectural decisions get an ADR in `docs/adr/` (`template.md`, index `README.md`, numbered, never rewritten, supersede with a new one). Everything else lives in the issue and AGENTS.md invariants. Commit messages and docs never cite plan/spec files.
- macOS 27+/iOS 27+. Swift 6.4, Swift 6 mode, complete strict concurrency, zero warnings.

## Doc rules (read before editing any AGENTS.md)

- Audience = agents only. Max density: facts, ids, invariants, numbers, rationale only when it prevents a wrong change. No padding, intros, recaps, tutorials, history.
- Root = cross-cutting rules + index (loaded every turn). Area notes go in the AGENTS.md of the dir owning the code; create one if absent, with a sibling `CLAUDE.md` containing exactly `@AGENTS.md` (the only way it loads); inside a SwiftPM target's sources list both in `exclude:`, in an app folder's `membership-exceptions`.
- Two tiers (#498): AGENTS.md (auto-loaded) = invariants, ids, limits, "a new X needs: …" checklists: what prevents a wrong change on EVERY visit. How-it-works (sequences, state machines, private-API paths, exact numbers, id lists) = `docs/internals/<area>.md`, never auto-loaded, linked by a "Read … before changing <triggers>" line. Delete what code, types or tests already say.
- Budget (`AgentsDocSizeGuardTests`): root ≤ 12 KB, each AGENTS.md ≤ 20 KB, root + ancestors + file ≤ 32 KB. Past 90% it warns (#790): move how-it-works out before adding. Never raise a limit. Internals unbudgeted.
- Update the owning file in the same change that alters the documented behavior. Delete notes made false; don't append contradictions.
- Index (read the one for the dir you touch):
  - `apps/mac/` Mac app, menu bar helper, hosts/remote/settings/sidebar UI; `apps/mac/UITests/` UI-test run policy + harness
  - `apps/ios/` iOS app (ADR 0002): flavors, App Group/keychain, adaptive layout, iOS UI-test lane
  - `scripts/` test.sh lanes, the few direct xcslot uses, verify scope, run.sh
  - `packages/PercolatorUI/` transcript, composer, status bar, capability-driven UI, motion
  - `packages/PercolatorClient/` DaemonStore, Hosts, per-session models + topics
  - `packages/PercolatorProtocol/` wire, Noise
  - `packages/PercolatorSlots/` `xcslot` slot queue store, admission, watchdog
  - `packages/PercolatorCore/Sources/PercolatorCore/<Area>/`: `Remote`, `Agents` (+`Providers/Codex`, `Attachments`), `Config`, `Git`, `Diff`, `Disk`, `Sessions`, `Accounts`, `Terminals`, `MenuBar`, `Files`, `LinkPreviews`, `Slots`, `Icons`, `Ports`, `Notifications`, `Person`, `Browser`, `Simulators`
  - `packages/PercolatorCore/Sources/PercolatorStore/` database
  - `.../PercolatorMCPKit/` `percolator-mcp` (agent tools MCP server); `.../PercolatorSimWorkerKit/` `percolator-sim-worker`
  - `helpers/browser-host/` CEF browser host (only non-Swift code: Obj-C++/C++20)
  - `docs/internals/testing.md` (time limits, clocks, uncancellable waits), `docs/internals/github.md` (labels, board ids)

## Build & Test

```bash
scripts/test.sh 2>&1 | xcsift -f toon -E                      # all packages + browser host; check the exit code (xcsift can't parse C++)
scripts/test.sh PercolatorCore --filter Config 2>&1 | xcsift -f toon -E   # one package, optionally filtered
scripts/test.sh --host            # browser host C++ tests; plain text: read `<suite>: N checks, M failures` + exit code
scripts/affected-packages.sh   # verify lanes; a package lane = diff-coverage.sh <Pkg> (exit 1 uncovered, 2 failed)
swift build --package-path packages/PercolatorCore && swift run --package-path packages/PercolatorCore percolatord   # also builds percolator-pty-helper
scripts/build.sh [--release] [--ios]   # Mac app; --ios: iOS app (simulator)
scripts/test.sh --mac|--ios|--ui-ios   # app-hosted unit tests; iOS lanes: apps/ios/AGENTS.md
scripts/test.sh --ui              # UI tests: apps/mac/UITests/AGENTS.md
scripts/release.sh [--version <v>] [--publish]   # apps/mac/AGENTS.md Release
```

- Queue (#1011): scripts run plain `swift`/`xcodebuild`; the xcslot shims on PATH queue them in machine-wide slots (`xcslot status`), split builds from tests, isolate simulators, route Mac UI tests to the VM. Scripts never call `xcslot` (exceptions: `scripts/AGENTS.md`). A queued command may wait: background it with a fallback `until` loop/Monitor; never end a turn on its notification alone. Exit 75 = queue full past `XCSLOT_MAX_WAIT`: retry later or ask. Exit 124 = xcslot killed a hung/over-long command and printed its hang report: report the hung test, never retry blindly.
- UI tests: `scripts/test.sh --ui` only, never set `XCSLOT_UI_SCREEN`/`XCSLOT_VM`. Read `apps/mac/UITests/AGENTS.md` before any `--ui` run.
- Debug state `~/.percolator-dev`, Release `~/.percolator` (`PercolatorHome`); `PERCOLATOR_HOME` overrides; never shared.
- Lint: SwiftLintBuildToolPlugin on every target incl. tests and app targets. Fix a finding or disable the rule (config/inline) with a reason. `swift build` shows only plugin errors; warnings: `scripts/build.sh`. More: `scripts/AGENTS.md` Lint.

## Layout (one-way deps, `LayeringGuardTests` enforces)

- `PercolatorProtocol`: wire models, envelopes, frame codec, transport, Noise. No deps.
- `PercolatorSlots`: `SlotsClient`, `xcslot` CLI, private `Slots`. No deps; Core only.
- `PercolatorCore`: daemon logic + `percolatord`. Deps: Protocol, SlotsClient, `PercolatorStore` (ADR 0026: daemon DB, sole GRDB user, API GRDB-free). `percolator-mcp`, `percolator-ui-harness` (+ their kits) = daemon clients: Protocol + Client only, never Core. `PercolatorSimWorkerKit` (+`percolator-sim-worker`): Apple frameworks only, no Percolator module; only Core's tests import it.
- `PercolatorClient`: connection, `DaemonStore`, `TrustCenter`, `AgentSession` (+`TasksModel`, one per agent via `AgentSessionRegistry`). Deps: Protocol only. Core and Client never depend on each other (Core tests may use Client).
- `PercolatorUI`: tokens + components both apps use; each AppKit host has a UIKit twin or is macOS-only. Deps: Client. Third-party (swift-markdown, SwiftTreeSitter, grammars, SwiftTerm) only here (Sparkle: Mac app).
- `apps/mac` (app, menu bar helper, `Shared`), `apps/ios`: Deps Protocol, Client, UI; never Core/Slots. Platform-free logic lives in Client/UI.
- `tools/ProjectFormatCheck` (ADR 0011): app project guard; third-party too.

## Rules

- Bash in a worktree session: one plain command per call, literal args. Guard refuses `rtk` commands with runtime-computed args (globs, `$(…)`, `$VAR`) and long `;`/`|` chains. Resolve a path in one call, use the literal next.
- Swift Testing only (`@Test`, `#expect`); each test in the lowest package that can host it.
- Test executables (fake CLIs, scripts, app bundles): never write a fresh one per test; Gatekeeper scans each new file and a backlog hangs runs (`scripts/AGENTS.md` Gatekeeper, `FakeExecutable`).
- Every `@Suite` carries `.timeLimit(...)` (default `.minutes(1)`, `SuiteTimeLimitGuardTests`), and every wait observes cancellation (`CancellableWaitGuardTests`): read `docs/internals/testing.md` before writing waits, timeouts or process handling in tests.
- Time-based logic takes `any Clock<Duration>`; tests inject `ManualClock`, never real sleeps for logic. No wall-clock waits in unit tests: `waitFor`/`staysFalse(for:)` (`WallClockWaitGuardTests`). Pattern: `docs/internals/testing.md`.
- Only the daemon touches git, processes, PTYs, filesystem. Exceptions (`apps/mac/AGENTS.md`): Mac app reads a local cached full-res screenshot, stats This Mac preview files.
- IDs host-qualified (`QualifiedID<Tag>`, wire `"host:local"`).
- Persisted/wire models: new fields optional (or `decodeIfPresent` + default). Bump `StateStore.schemaVersion` only for changes older daemons can't read.
- `ProtocolVersion`: peers must match exactly. Bump `ProtocolVersion.current` on ANY wire addition (request method, result kind, event name, envelope type, agent event type, error code, data-frame layout, field on existing message); `WireSurfaceTests` pins each version's surface.
- Layout: daemon owns each session's layout, changed only via `layout.apply` (no whole-layout writes). Tab selection, window frames, sidebar state per client (`ClientSceneState`).
- Tab placement (#666): `SessionLayout.openingRegion` is THE rule (daemon, apps, tools; never a per-caller default): open tab stays; else named region; else beside its browser/simulator/preview siblings; else `Surface.defaultRegion` (agent/home/settings main, terminal bottom, rest side). Agent tools drop a named region while siblings are open (`region(forAgentOpening:)`). Popups: after opener.
- Remote session streams need `sub session:<id>` (`Remote/AGENTS.md`); client models hold it via `SessionTopic`, never `sub` by hand.
- Commits: `type: description (#issue)` (feat, fix, chore, refactor, test, docs, build). Push to `main` on hsousa/percolator as work lands.
- Issues: GitHub `hsousa/percolator`, create with `/ptr:create-issue`; milestone `v1`, `epic` holds sub-issues. Labels, board ids, cancelling by hand: `docs/internals/github.md`.

## Context hygiene

- Read ranges or Grep; no whole-file dumps of Swift files >200 lines.
- Work inline by default: main-thread context is cached, a subagent starts cold. Subagent only for parallel work on disjoint files or a broad read-only sweep whose detail you won't need; always pass `model`. Builds/tests run inline through xcsift; never paste raw logs.
- Context >250k: finish the current step, report state, suggest a fresh session.
