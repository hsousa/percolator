# Percolator — Agent Instructions

Percolator (codename): personal native agentic IDE. Per-Mac daemon `percolatord` owns projects, sessions (project root | git worktree), agents, terminals, git. macOS app (iOS later) = thin clients over framed JSON protocol.

- Specs: `docs/superpowers/specs/2026-10-16-percolator-v1-design.md`, `.../2026-10-16-percolator-design-system.md`. `docs/superpowers/{specs,plans}` = frozen history: read only when an issue points there, never add files.
- Decisions (#389): routine issues = issue text + tests, no spec/plan file. Design-heavy work ends in decisions + sub-issues. Hard-to-reverse architectural decisions get an ADR in `docs/adr/` (`template.md`, index `README.md`, numbered, never rewritten, supersede with a new one). Everything else lives in the issue and AGENTS.md invariants. Commit messages and docs never cite plan/spec files.
- macOS 27+/iOS 27+. Swift 6.4, Swift 6 mode, complete strict concurrency, zero warnings.

## Doc rules (read before editing any AGENTS.md)

- Audience = agents only; no human reads these. Max density: facts, ids, invariants, numbers, rationale only when it prevents a wrong change. No prose padding, markdown decoration, intros, recaps, tutorials, history/changelog narration.
- Keep root short (always loaded, cost paid every turn). Area notes go in the AGENTS.md of the dir that owns the code; create one if absent. Root holds only cross-cutting rules + the index below.
- Nested AGENTS.md are auto-loaded by Claude Code only via a sibling `CLAUDE.md` containing exactly `@AGENTS.md` (nothing else). Never put content in CLAUDE.md. Create the stub with each new AGENTS.md; inside a SwiftPM target's sources also list both in that target's `exclude:` (else "unhandled files" warning).
- Size budget (#382): each AGENTS.md ≤ 20 KB, all together ≤ 250 KB; `AgentsDocSizeGuardTests` (Protocol tests) fails past either. Write invariants and "a new X needs: …" checklists only; delete what code, types or tests already say. Over budget = cut, never raise the limit.
- Update the owning file in the same change that alters the documented behavior. Delete notes made false; don't append contradictions.
- Index (read the one for the dir you touch):
  - `apps/mac/` Mac app, menu bar helper, hosts/remote/settings/sidebar UI, UI tests harness
  - `apps/ios/` iOS app (ADR 0002): flavors, App Group/keychain, adaptive layout
  - `packages/PercolatorUI/` transcript, message actions, composer/slash, status bar, capability-driven UI, motion
  - `packages/PercolatorClient/` DaemonStore, Hosts
  - `packages/PercolatorProtocol/` wire, Noise
  - `packages/PercolatorSlots/` `xcslot` build/test slot queue store, admission
  - `packages/PercolatorCore/Sources/PercolatorCore/` `Remote/`, `Agents/` (+`Providers/Codex/`, `Attachments/`), `Config/` (layers, trust gate, file editor, watcher), `Git/` (live `Session.git`), `Sessions/`, `Accounts/`, `Terminals/`, `MenuBar/`, `Files/`, `LinkPreviews/`, `Slots/`, `Icons/`, `Ports/` (session dev server discovery), `Notifications/` (host notifications: policy, `HostNotifier`), `Browser/` (browser host supervisor `BrowserHostClient` + `UnixSocketHostLauncher`, host app `helpers/browser-host/`), `Simulators/` (simulator service, controls, worker supervision)
  - `packages/PercolatorCore/Sources/PercolatorMCPKit/` `percolator-mcp` (agent browser, simulator, workspace tools MCP server, stdio)
  - `helpers/browser-host/` CEF browser host (only non-Swift code: Obj-C++/C++20), page policy + NDJSON codec, build/sign/fetch scripts `scripts/browser-host/`, embedded by `apps/mac/Scripts/embed-browser-host.sh`
  - `packages/PercolatorCore/Sources/PercolatorSimWorkerKit/` `percolator-sim-worker` (per-simulator worker: NDJSON loop, op table, capability probe, framebuffer, HID, keyboard, accessibility tree, AX settings helper; Apple frameworks only, no Percolator module; embedded in `Contents/Helpers`)

## Build & Test

```bash
scripts/test.sh 2>&1 | xcsift -f toon -E                      # all packages + browser host C++ tests (no extra args); xcsift doesn't parse the C++ suites' output: check the exit code
scripts/test.sh PercolatorCore 2>&1 | xcsift -f toon -E           # one package
# Protocol/Client/UI lanes also build generic/platform=iOS in the same ticket (scripts/test-package.sh); failure fails the run; skipped when extra args (--filter) are given
scripts/test.sh --host            # browser host C++ tests only (= BrowserHost; scripts/browser-host/test.sh, queued weight 1); plain text, not for xcsift (reports "incomplete"): read the `<suite>: N checks, M failures` lines + exit code
scripts/test.sh PercolatorCore --filter Config 2>&1 | xcsift -f toon -E
scripts/diff-coverage.sh PercolatorCore   # changed lines (vs merge-base origin/main, incl. working tree) no test executes; full package run, exit 1 = uncovered; tests: scripts/tests/test-diff-coverage.sh. Instruments via -Xswiftc flags; lcov export queued ("coverage <pkg>", 10m cap), peak RSS <100 MB (#411). Never `swift test --enable-code-coverage` (test.sh refuses): SwiftPM's own JSON export of PercolatorUI passes 5 GB in 3 s, unbounded
swift build --package-path packages/PercolatorCore && swift run --package-path packages/PercolatorCore percolatord   # run daemon; also builds percolator-pty-helper (terminals need it next to percolatord)
scripts/build.sh [--release]      # Mac app
scripts/test.sh --mac             # unit tests hosted by Debug app (Debug only)
scripts/test.sh --ui              # UI tests, see policy below
scripts/release.sh [--version <v>] [--publish]   # sign, notarize, appcast, upload, tag (#114, #264): next YY.N from mac/ tags, needs compiled release-notes/mac/<v>.md (scripts/release-notes/compile.sh mac <v>): docs/releasing.md, apps/mac/AGENTS.md
```

Queue: `scripts/test.sh` (per package + `test BrowserHost`; `--mac` weight 1, local `--ui` weight 2), `scripts/build.sh`, `scripts/test-vm.sh` run through `scripts/xcslot` (shim: `xcslot` on PATH, else builds `packages/PercolatorSlots`; fails open = runs unqueued) = machine-wide slots shared by all worktrees; `scripts/xcslot status` shows the queue. A queued command may wait: give the Bash call a long timeout or run it in background and wait once; never poll. Exit 75 = queue full past `XCSLOT_MAX_WAIT`: retry later or ask. Exit 124 = xcslot killed a hung/over-long command (default 60 min run / 10 min no output+CPU; `--max-run`/`--max-idle` or `XCSLOT_MAX_RUN`/`XCSLOT_MAX_IDLE`; `scripts/test.sh` per lane: `PERCOLATOR_TEST_MAX_RUN_<PACKAGE upper-cased|BROWSERHOST|MAC|UI>` > `PERCOLATOR_TEST_MAX_RUN`; VM `--ui` lane: that UI cap is the inner xcode ticket's (default 3h, `PERCOLATOR_VM_MAX_RUN` to `test-vm.sh`), outer vm ticket = `XCSLOT_MAX_WAIT` + inner + 5 min): test.sh prints this run's newest hang report for the lane's label (`test <lane>`; VM lane `ui vm`) + tests started, not finished; the report (`<xcslot home>/v1/hangs/` on this Mac, VM lane too: both tickets are host xcslot runs; the inner one sees the guest's xcodebuild output) has those, the last output, process tree (host side: `test-vm.sh`/`tart exec`, not guest processes), samples. Report the hung test, never retry blindly. `XCSLOT_DISABLE=1` bypasses. `scripts/install-xcslot.sh` installs to `~/.local/bin` (`--shims`: also user-level `xcodebuild`/`swift` queue shims). Details: `packages/PercolatorSlots/AGENTS.md`.

Debug state `~/.percolator-dev`, Release `~/.percolator` (`PercolatorHome` in PercolatorProtocol); `PERCOLATOR_HOME` overrides. Debug/Release never share state. Pipe app/ui scripts through `xcsift -f toon -E`.

Lint: SwiftLintBuildToolPlugin (SwiftLintPlugins) on every package target incl. tests and the Mac app target. One config root `.swiftlint.yml`, symlinked at each package root and `apps/mac`; tests use `packages/swiftlint-tests.yml` (symlink `Tests/.swiftlint.yml` in each package and `apps/mac/{Tests,UITests}`, those two in `project.yml` `excludes`). Mac test targets run no lint plugin: from `apps/mac` run `<plugin swiftlint> lint Sources Tests UITests`. Fix a finding or disable the rule (config/inline) with a reason. `swift build` shows only plugin errors; warnings: `scripts/build.sh` or `.build/artifacts/swiftlintplugins/.../swiftlint lint Sources Tests` from a package root.

## Layout (one-way deps)

- `packages/PercolatorProtocol`: wire models, envelopes, frame codec, transport, Noise. No deps.
- `packages/PercolatorSlots`: library `Slots` (machine-wide slot queue store, admission) + `xcslot` CLI. Leaf, no deps. Only Core may depend on it; Protocol, Client, UI, app never.
- `packages/PercolatorCore`: daemon logic + `percolatord`. Deps: Protocol, Slots. Also `percolator-mcp` (+`PercolatorMCPKit`): a daemon client, Protocol + Client only, never Core.
- `packages/PercolatorCore/Sources/PercolatorSimWorkerKit` (+`percolator-sim-worker`): Apple frameworks only (Foundation, CoreGraphics, IOSurface, XPC, CryptoKit, ObjectiveC, Darwin, Synchronization), imports no Percolator module; Core never imports it (only `PercolatorCoreTests` do).
- `packages/PercolatorClient`: connection, `DaemonStore`, `TrustCenter`, `AgentSession`(+`TasksModel`, shared per agent via `AgentSessionRegistry`). Deps: Protocol only.
- `packages/PercolatorUI`: tokens + components both apps use (`Agent/`, `Highlighting/`); each AppKit host has a UIKit twin or is macOS-only. Deps: Client. Third-party (MarkdownView, swift-markdown, SwiftTreeSitter, grammars, SwiftTerm) allowed here only (Sparkle: the Mac app only).
- `apps/mac`: app (`Sources`), menu bar helper (`MenuBar`, target `PercolatorMenuBar`), shared (`Shared`). Deps: Protocol, Client, UI; never Core.
- `apps/ios`: iOS app, no local daemon. Deps: Protocol, Client, UI; never Core/Slots. Platform-free app logic lives in Client/UI, both apps are thin shells.
- `LayeringGuardTests` (Protocol tests) enforces for packages, each app's sources and `project.yml`.
- Core and Client never depend on each other (Core tests may use Client).

## Rules

- Bash in a worktree session: one plain command per call, literal args. Guard refuses `rtk` commands with runtime-computed args (globs like `DerivedData/Percolator-*`, `$(…)`, `$VAR`) and long `;`/`|` chains. Resolve a path in one call (`xcodebuild -showBuildSettings`), use the literal next.
- Swift Testing only (`@Test`, `#expect`); each test in the lowest package that can host it.
- Time limits (#371): every `@Suite` (and top-level `@Test`; a type holding `@Test`s needs `@Suite`) carries `.timeLimit(...)`, default `.minutes(1)`; the shortest applying limit wins, so a suite's limit ≥ every limit inside it (env-gated real-device/benchmark suites `.minutes(5)`+). Past the limit `.timeLimit` records an issue and cancels the test's task; the run ends only once the awaited work observes cancellation. Not cancellable (still hang): `await` on an unstructured `Task`'s `.value`, a continuation without a cancellation handler, a loop around `try? await sleep` (swallows the `CancellationError`), synchronous blocking (locks, semaphores, `waitUntilExit`). Backstop: xcslot's run cap/idle watchdog (exit 124). Guard: `SuiteTimeLimitGuardTests` (Protocol tests; scans every package's `Tests` + `apps/mac/{Tests,UITests}`).
- Time-based tests (#371): production code with sleeps/timeouts/graces takes `any Clock<Duration>` (default `ContinuousClock()`); tests inject `ManualClock` (copies: `PercolatorCore/Tests/PercolatorCoreTests/Support`, `PercolatorClient/Tests/PercolatorClientTests/Support`, `PercolatorUI/Tests/PercolatorUITests/Support`; SwiftPM can't share test files; `ManualClockSyncTests` in Protocol tests fails if they differ: edit all). Pattern: `await clock.waitForSleepers(n)`, assert `sleeperCount`, then `advance(by:)`; never real sleeps for logic. `ManualClock.sleep`/`waitForSleepers` handle cancellation, so an un-advanced wait ends at `.timeLimit` as a failure (not a hang); the hang risk is a non-cancellable wait around it (above). Still always pair a wait with an advance. Model: `SimulatorWarmGraceTests`.
- Only the daemon touches git, processes, PTYs, filesystem. Exception: the Mac app reads a local daemon's cached full-resolution screenshot (`apps/mac/AGENTS.md` Simulator tabs).
- IDs host-qualified (`QualifiedID<Tag>`, wire `"host:local"`).
- Persisted/wire models: new fields optional (or `decodeIfPresent` + default). Bump `StateStore.schemaVersion` only for changes older daemons can't read.
- `ProtocolVersion`: peers must match exactly. Bump `ProtocolVersion.current` (now 82) on ANY wire addition (request method, result kind, event name, envelope type, agent event type, error code, data-frame layout, field on existing message); `WireSurfaceTests` pins each version's surface.
- Layout ownership: daemon owns each session's layout, changes only via `layout.apply` (no whole-layout writes). Tab selection, window frames, sidebar state per client (`ClientSceneState`).
- Diff (`Diff/`: `DiffService`, `DiffComputer`, `FileWatcher` (`onChange` gets `FileEvents`: changed paths + `rescan` for must-scan/dropped/root-changed); `SessionWatches` = one FSEvents stream per session shared by Diff and Files (`Files/AGENTS.md`)): `DiffService` only code running `git diff` for clients; summaries to connections that sent `diff.subscribe` (pushed `diff` envelope, newest-only); hunks per file (`diff.file`). Read-only: no stage/discard/commit.
- Remote topics: remote daemon admits a session's agent/terminal/diff/files stream only after `sub session:<id>` on that connection (else `notSubscribed`). Every per-session client model (`AgentSession`, `TerminalSession`, `DiffSession`, `FilesSession`) takes a `SessionTopic` (registries' `init(store:)` wire it) and holds the topic first subscribe → stop; never `sub` by hand. This Mac's store (`joinsTopics: false`) sends none.
- Unread: `Session.unread` daemon-owned (set when turn ends; cleared when next starts or `session.markSeen`). Notifications: daemon decides (Core `Notifications/`, pushed to subscribed connections), each client app posts (Mac `NotificationController`); a session a connection reports as viewing (Mac: key window of the active app) is never notified, decided daemon-side per connection.
- Full Disk Access (#243): daemon probes by opening TCC.db (`FullDiskAccessProbe`; DEBUG `PERCOLATOR_FULL_DISK_ACCESS_PROBE` = file to probe instead), `Snapshot.fullDiskAccess`, re-probed every hello + `host.checkAccess`, `host.access` on change (not local-only). Grant goes to the Percolator app (LaunchAgent's responsible process; verified on macOS 27, applies to the running daemon without restart: Check Again clears it).
- Fixtures: agent tests use `FakeClaude` (`Tests/PercolatorCoreTests/Support`), no tokens; sign-in tests use its `#partial`, `#waitfile`/`touch`, `#signal`, `#browser` steps (`LoginFixture`). Refresh Claude recordings with `scripts/record-claude-fixture.sh`; never hand-edit fixtures. Codex: see `Agents/Providers/Codex/AGENTS.md`.
- Commits: `type: description (#issue)` (feat, fix, chore, refactor, test, docs, build). Push to `main` on hsousa/percolator as work lands.
- Issues: GitHub `hsousa/percolator`, create with `/ptr:create-issue`. Labels: type (`feature`,`bug`,`scaffolding`,`design`), priority (`P1-high`,`P2-medium`,`P3-low`), `area:*`; `epic` holds sub-issues; milestone `v1`.
- Board: Percolator (https://github.com/users/hsousa/projects/3, `PVT_kwHOAB-B8s4BnzZj`, needs `project` scope). Status field `PVTSSF_lAHOAB-B8s4BnzZjzhmWVLU`: Todo `f75ad846`, In Progress `47fc9ee4`, Done `98236657`, Cancelled `29603e5f`. New issues → Todo (board workflows); `/ptr:issue` sets In Progress; closing (`/ptr:done`) → Done; Cancelled by hand via `gh project item-edit`. Priority/Type board fields unused (labels carry them).

## Context hygiene

- Read ranges (offset/limit) or Grep; no whole-file cat/sed dumps of Swift files >200 lines.
- Work inline by default: main-thread context is cached, a subagent starts cold (system prompt + AGENTS.md + re-reads). Subagent only for parallel work on disjoint files or a broad read-only sweep whose detail you won't need; always pass `model`. Builds/tests run inline through xcsift.
- Context >250k: finish the current step, report state, suggest a fresh session.
- Pipe build/test output through xcsift (see Build & Test); never paste raw logs.

## UI-test run policy

`scripts/test.sh --ui` picks its lane; always call it, never `xcodebuild` directly. `PERCOLATOR_UI=vm|local|auto` overrides (`local` refused without `PERCOLATOR_ALLOW_LOCAL=1`); agents never set either.
- VM lane (when `tart` + `percolator-golden` image exist and `CI` unset; `scripts/test-vm.sh`, `docs/ui-tests-vm.md`): throwaway Tart macOS VM clone; never touches screen/host apps/`~/.percolator-dev`; works while host locked; any worktree/background subagent/agent loop may use it concurrently; max 2 VMs at once (Apple license) = xcslot pool `vm` (`XCSLOT_VM_BUDGET`), extra runs queue (exit 75 = none in time).
- Local lane (fallback: CI, other Mac, no image): uses this Mac's screen, prints a notice. Run only for UI-flow change (sheet, route, tab, menu command, accessibility id, launch-arg behavior) or UI bug fix; announce first ("UI tests will take over the screen for ~N min"); never from background subagent or agent loop; one at a time across worktrees (Debug state shared); Percolator Dev not running.
- On a Mac with the VM lane an agent never starts the local lane or the hitch measurement on its own: finish VM verify, say "hitch run needed", wait. Hitch run: once per branch right before merge, only for transcript table/row height/scrolling changes.
- Both lanes: scope with `-only-testing:PercolatorMacUITests/<Suite>`; run once per issue at verify (not after each edit), then re-run only failing suite (max 3 retries, then ask); write UI test while implementing, run at verify; whole lane only before merging an epic or after changing harness (`PercolatorUITestCase`, launch flags); wait inside one foreground Bash call with a timeout, never poll a log per turn; check `Executed N tests` (wrong `-only-testing` name or file missing from project (`xcodegen generate`) silently runs 0; VM lane exits 3 on green run with zero tests). A failed assertion ends the runner (async tests, `continueAfterFailure = false`); xcodebuild relaunches it for the rest ("Restarting after unexpected exit…") and the final `Executed N` (and xcsift totals) count only the last launch: count `Test Case … passed|failed` lines or the xcresult (`.build/vm-results/<run>/`).
- iOS lane: iOS simulator app against a Mac-hosted TestDaemon; never takes the screen: any agent/worktree may run it locally, queued via xcslot. Same scoping/run-once rules.
- Harness/suite details: `apps/mac/AGENTS.md`, `apps/ios/AGENTS.md`.
