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
swift run --package-path packages/PercolatorCore percolatord          # run the daemon (debug: ~/.percolator-dev; release: ~/.percolator; PERCOLATOR_HOME overrides both)
```

Debug and Release never share state: a Debug build (`swift run`, `swift test`, the Debug app) keeps its socket, lock, state and worktrees in `~/.percolator-dev`, a Release build in `~/.percolator` (`PercolatorHome` in PercolatorProtocol, so the daemon and its clients agree). The Mac app's XcodeGen Debug/Release configs (separate bundle ID, LaunchAgent label and embedded daemon, #41) build on this.

## Layout

- `packages/PercolatorProtocol` — wire models, envelopes, frame codec, transport. No dependencies.
- `packages/PercolatorCore` — daemon logic + `percolatord` executable. Depends on PercolatorProtocol only.
- `packages/PercolatorClient` — client connection + (later) observable store. Depends on PercolatorProtocol only.
- Layering is one-way; Core and Client never depend on each other (Core's *tests* may use Client).

## Rules

- Swift Testing only (`@Test`, `#expect`); put each test in the lowest package that can host it.
- Only the daemon touches git, processes, PTYs or the filesystem.
- IDs are host-qualified (`QualifiedID<Tag>`, wire form `"host:local"`).
- Persisted and wire models: new fields must be optional (or decoded with `decodeIfPresent` + a default) so older state files and peers still decode. Bump `StateStore.schemaVersion` only for changes older daemons can't read.
- Agents: only `ClaudeAdapter` knows Claude's stream-json/transcript format. Long-lived children (agents) start only through `ManagedProcess` (own process group, explicit environment); short commands use `ProcessRunner`. Agent output goes to `ConversationHub`; only `StateStore` publishes state events.
- Trust: `claude -p` honours a workspace's committed `.claude/settings.json` (hooks included) without Claude's trust dialog, exactly like running `claude` there by hand, so adding a project trusts what it commits under `.claude/`. Percolator doesn't filter it (`--setting-sources` would also drop the project's permission rules); per-project trust gates the repo's `.percolator.json` commands: the daemon ignores them until the person approves their hash (`project.trust` shows it, `project.setTrust` approves it, `Project.trustedConfigHash` stores it) and stops honouring them when any of them changes. Config paths (`claude.settings`) must be absolute or `~`.
- Agent tests use `FakeClaude` (`Tests/PercolatorCoreTests/Support`) — no tokens. Refresh recorded Claude output with `scripts/record-claude-fixture.sh` when Claude Code changes its format; never hand-edit fixtures.
- Commits: `type: description (#issue)` (feat, fix, chore, refactor, test, docs, build). Push to `main` on hsousa/percolator as work lands.
- Issues: track everything on GitHub (`hsousa/percolator`) so nothing is lost between sessions — use `/percolator:create-issue`. Labels: type (`feature`, `bug`, `scaffolding`, `design`), priority (`P1-high`, `P2-medium`, `P3-low`), `area:*`; epics (`epic`) hold sub-issues; milestone `v1`.
- Terminals: long-lived shells start only through `PTYProcess` (own session via `POSIX_SPAWN_SETSID`, process group registered with `ProcessGroupRegistry`/`ProcessGroupLedger`). Output goes to `TerminalOutputHub` (byte-offset addressed scrollback ring, bounded coalescing per-subscriber buffers), never `EventHub`/`ConversationHub`. Terminal metadata lives in `Session.terminals` (`StateStore` publishes). Restore: a clean stop leaves terminals `running` on disk and the next start respawns them with persisted scrollback; `ProcessGroupLedger` kills orphans on startup.
- Terminal tests use `FakeShell` (`Tests/PercolatorCoreTests/Support`), `TerminalProbe` and a private `ProcessGroupRegistry`; no real login shells.
- `ProtocolVersion`: peers must match exactly. Bump `ProtocolVersion.current` on ANY wire addition (request method, result kind, event name, envelope type, data-frame layout); `WireSurfaceTests` pins each version's surface.
