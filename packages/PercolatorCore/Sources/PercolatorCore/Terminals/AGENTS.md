# Terminals

- Long-lived shells start only through `PTYProcess` (own session via `POSIX_SPAWN_SETSID`, process group registered with `ProcessGroupRegistry`/`ProcessGroupLedger`).
- pty is the child's controlling terminal (^C, native SIGWINCH, job control): `PTYProcess` spawns `percolator-pty-helper` (second executable in PercolatorCore, found next to `percolatord` or test bundle by `PTYSpawnHelper` (`BundledExecutable`, shared with `XcslotHelper`), embedded in `Contents/Helpers` by `embed-daemon.sh`), which issues `TIOCSCTTY` and execs program in place (same pid, argv, env). Missing helper → `spawnHelperMissing`.
- Env = daemon `base` (`Daemon.baseEnvironments`): while `xcslot.shims` is on, shims first on PATH and `ZDOTDIR` = the zsh wrapper (`ZshWrapper`, keeps them first after `path_helper`/user rc; `../Slots/AGENTS.md`).
- Output → `TerminalOutputHub` (byte-offset-addressed scrollback ring, bounded coalescing per-subscriber buffers), never `EventHub`/`ConversationHub`. Metadata in `Session.terminals` (`StateStore` publishes).
- Scrollback: `ByteRing` grows lazily to capacity (2 MiB). Periodic flush (5 s tick, `TerminalSupervisor.flushIdle`) writes a dirty terminal only after one quiet tick or 60 s of continuous output (`flushMaxStaleness`); ring copied on the actor, file written off it. Exit/shutdown flushes (`flushNow`) wait for the in-flight write first; a close during a write removes the file again.
- Restore: clean stop leaves terminals `running` on disk; next start respawns with persisted scrollback; `ProcessGroupLedger` kills orphans on startup (a terminal's job-control children by its session).
- Tests: `FakeShell` (`Tests/PercolatorCoreTests/Support`), `TerminalProbe`, private `ProcessGroupRegistry`; no real login shells. `PERCOLATOR_TERMINAL_SHELL` swaps shell (DEBUG only).
- SwiftTerm lives in PercolatorUI only; `TerminalSession` (Client) feeds a `TerminalOutputSink`.
