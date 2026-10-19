# Percolator — Agent Instructions

Percolator (codename) is a personal, native agentic IDE: a per-Mac daemon (`percolatord`) owns projects, sessions (project root or git worktree), agents, terminals and git; a macOS app (and later an iOS app) are thin clients over a framed JSON protocol.

- Specs: `docs/superpowers/specs/2026-10-16-percolator-v1-design.md`, `docs/superpowers/specs/2026-10-16-percolator-design-system.md`
- Plans: `docs/superpowers/plans/`
- Platforms: macOS 27+ / iOS 27+. Swift 6.4 toolchain, Swift 6 language mode, complete strict concurrency, zero warnings.

## Build & Test

```bash
scripts/test.sh 2>&1 | xcsift -f toon -E                      # all packages
scripts/test.sh PercolatorCore 2>&1 | xcsift -f toon -E           # one package
scripts/test.sh PercolatorCore --filter Config 2>&1 | xcsift -f toon -E
swift build --package-path packages/PercolatorCore && swift run --package-path packages/PercolatorCore percolatord   # run the daemon (debug: ~/.percolator-dev; release: ~/.percolator; PERCOLATOR_HOME overrides both); the build also makes percolator-pty-helper, which terminals need next to percolatord
```

Debug and Release never share state: a Debug build (`swift run`, `swift test`, the Debug app) keeps its socket, lock, state and worktrees in `~/.percolator-dev`, a Release build in `~/.percolator` (`PercolatorHome` in PercolatorProtocol, so the daemon and its clients agree).

### Mac app

- Layout: `apps/mac` (XcodeGen `project.yml`; the generated `Percolator.xcodeproj` is gitignored) over `packages/PercolatorUI`, `PercolatorClient` and `PercolatorProtocol`. The app never imports `PercolatorCore`; `LayeringGuardTests` (PercolatorProtocol tests) enforces it for the packages, the app sources and `project.yml`.
- Commands: `scripts/build.sh` (Debug), `scripts/build.sh --release`, `scripts/test.sh --mac` (unit tests, hosted by the Debug app), `scripts/test.sh --ui` (UI tests; extra args go to xcodebuild; any `-only-testing:` replaces the default target, e.g. `-only-testing:PercolatorMacUITests/RestoreUITests`). Pipe through `xcsift -f toon -E`.
- Window restore relies on `NSQuitAlwaysKeepsWindows`, which the app registers in `UserDefaults` at launch: with macOS's default ("Close windows when quitting an app" on) `@SceneStorage` is not restored after ⌘Q. The restore UI tests cover the default and quit with ⌘Q.
- The Debug app hosting the unit tests (`XCTestConfigurationFilePath`) never registers the LaunchAgent or connects (`LaunchOptions.isUnitTesting`), so `scripts/test.sh --mac` can't touch `~/.percolator-dev`.
- Configurations never share state:

| | Debug | Release |
|---|---|---|
| App name | Percolator Dev | Percolator |
| Bundle ID | `com.butitworks.percolator.debug` | `com.butitworks.percolator` |
| Icon | `resources/Percolator-dev.icon` | `resources/Percolator.icon` |
| LaunchAgent label | `com.butitworks.percolator.daemon.debug` | `com.butitworks.percolator.daemon` |
| Embedded daemon | `Contents/Helpers/percolatord` (SwiftPM debug) | same path (SwiftPM release) |
| Home | `~/.percolator-dev` | `~/.percolator` |

- Run: build, then `open` the built app from DerivedData (`.../Build/Products/Debug/Percolator Dev.app`). The app registers its own LaunchAgent for the embedded daemon; `Scripts/embed-daemon.sh` builds the daemon in the matching SwiftPM mode and writes the plist.
- Install (Release): `scripts/build.sh --release`, copy `.../Build/Products/Release/Percolator.app` to `/Applications` and open it; it registers its own LaunchAgent (approve it in System Settings > General > Login Items if macOS asks). To replace the install, quit the app, copy over it and reopen: a protocol-version mismatch makes the new app replace the old daemon (live terminals and agents restart). Debug "Percolator Dev" is never installed: run it from DerivedData; it only ever uses `~/.percolator-dev` and the `.debug` label.

## Layout

- `packages/PercolatorProtocol` — wire models, envelopes, frame codec, transport. No dependencies.
  - `Noise/` (`SecureTransport`, `HandshakeState`): `Noise_XX_25519_ChaChaPoly_SHA256` on CryptoKit, a `FrameTransport` decorator for remote connections (never the local socket); verified against cacophony's vector.
- `packages/PercolatorCore` — daemon logic + `percolatord` executable. Depends on PercolatorProtocol only.
  - `Diff/` (`DiffService`, `DiffComputer`, `FileWatcher`): the read-only diff, one FSEvents watcher per followed session.
- `packages/PercolatorClient` — client connection + the observable `DaemonStore` (and `TrustCenter`), and `AgentSession` (one agent's followed conversation, shared per agent through `AgentSessionRegistry`). Depends on PercolatorProtocol only.
- `packages/PercolatorUI` — design tokens and components iOS will reuse, including the agent surface (`Agent/`: `TranscriptBuilder`, `ToolSummary`, `Composer`, approval/question blocks) and `Highlighting/` (`CodeHighlighter`, tree-sitter grammars). Depends on PercolatorClient; third-party packages (MarkdownView, swift-markdown, SwiftTreeSitter, grammars) are allowed in PercolatorUI only.
- `apps/mac` — the Mac app. Depends on Protocol, Client, UI; never Core.
- Layering is one-way; Core and Client never depend on each other (Core's *tests* may use Client).

## Rules

- Swift Testing only (`@Test`, `#expect`); put each test in the lowest package that can host it.
- Only the daemon touches git, processes, PTYs or the filesystem.
- IDs are host-qualified (`QualifiedID<Tag>`, wire form `"host:local"`).
- Persisted and wire models: new fields must be optional (or decoded with `decodeIfPresent` + a default) so older state files and peers still decode. Bump `StateStore.schemaVersion` only for changes older daemons can't read.
- Agents: only `ClaudeAdapter` knows Claude's stream-json/transcript format. Long-lived children (agents) start only through `ManagedProcess` (own process group, explicit environment); short commands use `ProcessRunner`. Agent output goes to `ConversationHub`; only `StateStore` publishes state events. Snapshots and `agent.history` pages are cut to `ConversationWindow.byteBudget` (older items load on demand); idle conversations are evicted (`AgentSupervisor.evictIdleConversations`) and rebuilt from the transcript tail; `agent.subscribe` runs per agent off the connection read loop (`DaemonServer.follow`), and a slow or oversized stream ends only itself (`streamDropped`, `truncated`).
- Trust: `claude -p` honours a workspace's committed `.claude/settings.json` (hooks included) without Claude's trust dialog, exactly like running `claude` there by hand, so adding a project trusts what it commits under `.claude/`. Percolator doesn't filter it (`--setting-sources` would also drop the project's permission rules); per-project trust gates the repo's `.percolator.json` commands: the daemon ignores them until the person approves their hash (`project.trust` shows it, `project.setTrust` approves it, `Project.trustedConfigHash` stores it) and stops honouring them when any of them changes. Config paths (`claude.settings`) must be absolute or `~`.
- Agent tests use `FakeClaude` (`Tests/PercolatorCoreTests/Support`) — no tokens. Sign-in tests use its `#partial`, `#waitfile`/`touch` and `#signal` steps (`LoginFixture`). Refresh recorded Claude output with `scripts/record-claude-fixture.sh` when Claude Code changes its format; never hand-edit fixtures.
- Commits: `type: description (#issue)` (feat, fix, chore, refactor, test, docs, build). Push to `main` on hsousa/percolator as work lands.
- Issues: track everything on GitHub (`hsousa/percolator`) so nothing is lost between sessions — use `/percolator:create-issue`. Labels: type (`feature`, `bug`, `scaffolding`, `design`), priority (`P1-high`, `P2-medium`, `P3-low`), `area:*`; epics (`epic`) hold sub-issues; milestone `v1`.
- Terminals: long-lived shells start only through `PTYProcess` (own session via `POSIX_SPAWN_SETSID`, process group registered with `ProcessGroupRegistry`/`ProcessGroupLedger`). The pty is the child's controlling terminal (^C, native SIGWINCH, job control): `PTYProcess` spawns `percolator-pty-helper` (a second executable in PercolatorCore, found next to `percolatord` or the test bundle by `PTYSpawnHelper`, embedded in `Contents/Helpers` by `embed-daemon.sh`), which issues `TIOCSCTTY` and execs the program in place (same pid, argv and environment); terminals fail with `spawnHelperMissing` without it. Output goes to `TerminalOutputHub` (byte-offset addressed scrollback ring, bounded coalescing per-subscriber buffers), never `EventHub`/`ConversationHub`. Terminal metadata lives in `Session.terminals` (`StateStore` publishes). Restore: a clean stop leaves terminals `running` on disk and the next start respawns them with persisted scrollback; `ProcessGroupLedger` kills orphans on startup (a terminal's job-control children by its session).
- Terminal tests use `FakeShell` (`Tests/PercolatorCoreTests/Support`), `TerminalProbe` and a private `ProcessGroupRegistry`; no real login shells.
- `ProtocolVersion`: peers must match exactly. Bump `ProtocolVersion.current` (now 12) on ANY wire addition (request method, result kind, event name, envelope type, agent event type, error code, data-frame layout, a field on an existing message); `WireSurfaceTests` pins each version's surface.
- Layout ownership: the daemon owns each session's layout and changes it only through `layout.apply` (no whole-layout writes). Tab selection, window frames and sidebar state are per client (`ClientSceneState`). `DaemonStore` is the only mirror of daemon state (projects, sessions, agents' status) and changes only from a Welcome or an event; an `AgentSession` mirrors one agent's conversation (snapshot + `agent.subscribe` events) and takes turn activity from `DaemonStore` (`AgentActivity`), never from the transcript.
- UI tests run against a real `percolatord` via `TestDaemon` (`PERCOLATORD_BINARY`, `PERCOLATOR_HOME`; `PERCOLATOR_TERMINAL_SHELL` swaps the terminal shell and is DEBUG-only). They drive the real desktop and take over the screen (see the run policy below). Restore tests quit with Cmd-Q; force-kill restore of window state is not covered.
- UI-test run policy: package and `--mac` tests run freely; `--ui` does not. Run it only for a UI-flow change (sheet, route, tab, menu command, accessibility id, launch-arg behaviour) or UI bug fix, scoped with `-only-testing:PercolatorMacUITests/<Suite>`, once per issue at the verify step (not after every edit), then re-run only the failing suite (max 3 retries, then ask). Write the UI test while implementing, run it at verify. Announce before running ("UI tests will take over the screen for ~N min"); never run it from a background subagent or an agent loop. Run the whole lane only before merging an epic or after changing the harness (`PercolatorUITestCase`, launch flags). Wait inside one foreground Bash call with a timeout; never poll a log per turn. Check `Executed N tests`: a wrong `-only-testing` name or a file missing from the project (`xcodegen generate`) silently runs 0.
- Diff: `DiffService` is the only code that runs `git diff` for clients; summaries go to connections that sent `diff.subscribe` (a pushed `diff` envelope, newest-only), hunks are fetched per file (`diff.file`). Read-only: nothing stages, discards or commits.
- Unread: `Session.unread` is daemon-owned (set when a turn ends, cleared when the next starts or by `session.markSeen`). Notifications are the Mac app's (`NotificationPolicy` decides, `NotificationController` posts); a session a window is showing is never notified.
- Hand-off: an agent in `.terminal` mode has a terminal whose `agentID` is set and whose process is `claude --resume …` itself (`TerminalProgram`: explicit argv, no shell, so config text is never shell syntax; `TerminalInfo.command` only displays it, and restore/restart rebuild it through the `AgentCommandProvider`); `SessionManager` owns the transitions (`openAgentInTerminal`, `returnAgentToRendered`, a TUI exit, a tab close), `TranscriptTail` mirrors the transcript into `ConversationHub`, `resumeHandoffs()` restarts the mirror after a start. Prompts are refused with `inTerminal` meanwhile. The mirror only feeds the conversation: TUI turns during a hand-off don't set `unread`, don't notify and don't change the session's status.
- Accounts: the daemon owns a Claude account registry (`AccountStore`, `<home>/accounts/accounts.json`; per account `<home>/accounts/claude/<id>/` is `CLAUDE_SECURESTORAGE_CONFIG_DIR` and its `config/` is `CLAUDE_CONFIG_DIR`, with shared `~/.claude` content symlinked). `default` is reserved: no env vars, `~/.claude`, never stored, and it has no refresh/rename/remove. The overlay is applied in `ClaudeLaunch.environment` and `TerminalLaunch.environment` (hand-off terminals via `TerminalProgram.accountOverlay`); env precedence is shell < account overlay < `config.env` < `agent.env`. `Session.accountID` is the pin, locked after the first prompt; a missing or removed pin fails prompts with `accountUnavailable` and never falls back to Default. `Project.defaultAccountID` seeds new sessions. Sign-in is in the browser (`AccountLoginService`): `account.login` runs `claude auth login --claudeai` under the overlay through `ManagedProcess` (cwd home, stdout/stderr tails polled) and answers with the link it prints; the app opens it (never under `-UITesting`), the CLI's loopback callback finishes it, and `account.loginResult` reports it after a refresh. A paste prompt sends `account.loginNeedsCode`; the code goes in with `account.loginSubmitCode`. One login per account (a new one replaces it), in memory only, capped at 15 min; `account.loginCancel`, removing the account and shutdown kill it and publish no result. `isNewAccount` (honoured only for an account that never signed in and no session pins) removes the account when its login fails, is cancelled or its connection ends (`RequestHandling.connectionEnded`). Login events carry no state: `StateStore.publishNotice`, never in a snapshot; `DaemonStore.accountLogins` follows them and is cleared on reconnect; identity comes from `claude auth status --json` (`AccountService.refresh`), and an auth failure flags `needsReauth`. `DaemonStore.accounts` changes only from Welcome or the `accounts` event.
- Tint: `Project.tint` (`#RRGGBB`, validated by `TintHex`) is the person's choice, stored by the daemon; config's `appearance.tint` is not read.
- SwiftTerm lives in PercolatorUI only; `TerminalSession` (Client) feeds a `TerminalOutputSink`.
