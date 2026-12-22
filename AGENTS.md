# Percolator — Agent Instructions

Personal native agentic IDE. Per-Mac daemon `percolatord` owns projects, sessions (project root | git worktree), agents, terminals, git. macOS + iOS apps = thin clients over framed JSON protocol. macOS 27+/iOS 26+, Swift 6.4, Swift 6 mode, complete strict concurrency, zero warnings.

- Decisions (#389): routine issues = issue text + tests, no spec/plan file. Design-heavy work ends in decisions + sub-issues. Hard-to-reverse architecture = ADR in `docs/adr/` (`template.md`, index `README.md`, numbered, never rewritten; supersede with a new one). Commit messages and docs never cite plan/spec files.

## Doc rules (before editing any AGENTS.md)

- Audience = agents only; the person never reads them. Keep only what prevents a wrong change on EVERY visit to the dir: invariants, ids, limits, "ONE rule/home" pointers, "a new X needs: …" checklists. How-it-works (sequences, state machines, exact numbers, history, private-API paths) = `docs/internals/<area>.md`, never auto-loaded, linked by a "Read … before changing <triggers>" line. Delete what code, types, tests or this file already say.
- An area note lives in the AGENTS.md of the dir owning the code; a new one needs a sibling `CLAUDE.md` containing exactly `@AGENTS.md`; inside a SwiftPM target's sources list both in `exclude:`, in an app folder's `membership-exceptions`.
- Budget (`AgentsDocSizeGuardTests`): root ≤ 8 KB, each AGENTS.md ≤ 12 KB, root + ancestors + file ≤ 20 KB; warns past 90%. Never raise a limit.
- Update the owning file in the same change that alters the behavior; delete notes made false.
- Read when relevant: `apps/mac/UITests/AGENTS.md` (before any `--ui` run), `docs/internals/testing.md` (waits, timeouts, clocks, process handling in tests), `docs/internals/github.md` (issue types, priority, status ids, repo settings).

## Build & Test

```bash
scripts/test.sh 2>&1 | xcsift -f toon -E   # all packages + browser host; check the exit code
scripts/test.sh PercolatorCore --filter Config 2>&1 | xcsift -f toon -E   # one package, optionally filtered
scripts/test.sh --host | --guards | --mac | --ios | --ui-ios | --ui   # browser host C++ (plain text) | guard suites | app lanes
scripts/affected-packages.sh   # verify lanes for the branch
swift build --package-path packages/PercolatorCore && swift run --package-path packages/PercolatorCore percolatord
scripts/build.sh [--release] [--ios]   # Mac app; --ios: iOS app (simulator)
scripts/release.sh mac|ios|all [--version <v>] [--dry-run]   # docs/releasing.md; agents: /ptr:release
```

- Queue (#1011): scripts run plain `swift`/`xcodebuild`; xcslot shims on PATH queue them machine-wide (`xcslot status`). A queued command may wait: background it with a Monitor/`until` fallback; never end a turn on its notification alone. Exit 75 = queue full: retry later or ask. Exit 124 = xcslot killed a hung command and printed a hang report: report the hung test, never retry blindly.
- UI tests: `scripts/test.sh --ui` only, never set `XCSLOT_UI_SCREEN`/`XCSLOT_VM`.
- Debug state `~/.percolator-dev`, Release `~/.percolator`; `PERCOLATOR_HOME` overrides; never shared.
- Lint: SwiftLint plugin on every target. Fix a finding or disable the rule with a reason. `swift build` shows only plugin errors; warnings: `scripts/build.sh`.

## Layout (one-way deps, `LayeringGuardTests`)

- `PercolatorProtocol`: wire, frame codec, transport, Noise. No deps.
- `PercolatorSlots`: `SlotsClient`, `xcslot` CLI. No deps; used by Core only.
- `PercolatorCore`: daemon + `percolatord`. Deps: Protocol, SlotsClient, `PercolatorStore` (sole GRDB user, ADR 0026), `PercolatorVT` (sole `GhosttyVt` binary-target user, ADR 0049; pin: `docs/internals/ghostty-vt.md`). `percolator-mcp`, `percolator-ui-harness` (+kits) = daemon clients: Protocol + Client only. `PercolatorSimWorkerKit`: Apple frameworks only; only Core's tests import it.
- `PercolatorClient`: connection, `DaemonStore`, `TrustCenter`, `AgentSession`. Deps: Protocol. Core and Client never depend on each other (Core tests may use Client).
- `PercolatorUI`: shared tokens + components; each AppKit host has a UIKit twin or is macOS-only. Deps: Client. Third-party (swift-markdown, SwiftTreeSitter, grammars, SwiftTerm) only here (Sparkle: Mac app).
- `apps/mac`, `apps/ios`: Protocol, Client, UI; never Core/Slots. Platform-free logic lives in Client/UI.
- Non-Swift trees: `helpers/browser-host/` (CEF), `website/` (Astro).

## Rules

- Bash in a worktree session: one plain command per call, literal args. The guard refuses `rtk` commands with runtime-computed args (globs, `$(…)`, `$VAR`) and long `;`/`|` chains. Resolve a path in one call, use the literal next.
- Swift Testing only; each test in the lowest package that can host it. Every `@Suite` has `.timeLimit(...)` (default `.minutes(1)`); every wait observes cancellation.
- Time-based logic takes `any Clock<Duration>`; tests inject `ManualClock`. No wall-clock waits in unit tests: `waitFor`/`staysFalse(for:)`.
- Test executables (fake CLIs, scripts, app bundles): never a fresh file per test (Gatekeeper scans each new one; a backlog hangs runs): `FakeExecutable.install`, hard-link bundles.
- Only the daemon touches git, processes, PTYs, filesystem (app exceptions: `apps/mac/AGENTS.md`; iOS Share temp files).
- IDs host-qualified (`QualifiedID<Tag>`, wire `"host:local"`).
- Persisted/wire models: new fields optional (or `decodeIfPresent` + default). Breaking change: DB migration, never a version field.
- `ProtocolVersion`: bump `current` on ANY wire addition (request, result kind, event, envelope, agent event, error code, frame layout, field); `WireSurfaceTests` pins it. Peers connect inside each other's `ProtocolWindow` (ADR 0036): read `docs/internals/protocol.md` Window before a removal or new request.
- Layout: daemon owns each session's layout, changed only via `layout.apply`. Tab selection, window frames, sidebar state are per client (`ClientSceneState`).
- Tab placement: `SessionLayout.openingRegion` is THE rule everywhere (open tab stays; else named region; else beside browser/simulator/preview siblings; else `Surface.defaultRegion`). Agent tools: `region(forAgentOpening:)`. Popups: after opener.
- Remote session streams need `sub session:<id>`: client models hold it via `SessionTopic`, never `sub` by hand.
- User docs (`website/src/content/docs/docs/`): a user-visible change updates the page whose `covers:` names its code (`scripts/docs/check.sh`).
- Commits: `type: description (#issue)` (feat, fix, chore, refactor, test, docs, build). Push to `main` as work lands.
- Issues: `hsousa/percolator`, create with `/ptr:create-issue`. Type (Feature/Bug/Task), Priority field and status, not labels; a parent is a Feature with sub-issues. Ids, cancelling by hand: `docs/internals/github.md`.

## Context hygiene

- Read ranges; search via Grep or scoped paths (`grep -r packages` walks `.build`); no whole-file dumps of Swift files >200 lines.
- Ending a turn on a question: TaskStop stale background jobs (a late wake-up buries it).
- Work inline by default (cached context; a subagent starts cold). Subagent only for parallel work on disjoint files or a broad read-only sweep; always pass `model`. Builds/tests inline through xcsift; never paste raw logs.
- Context >250k: finish the current step, report state, suggest a fresh session.
