# Terminals

Read `docs/internals/terminals.md` before changing the PTY helper/spawn, env composition, scrollback flush, restore, OSC notifications, or terminal tests.

- Long-lived shells start only through `PTYProcess` (own session via `POSIX_SPAWN_SETSID`, process group registered with `ProcessGroupRegistry`/`ProcessGroupLedger`); `percolator-pty-helper` makes the pty the controlling terminal.
- Restart and restore run only a preset's command as the config says now; a stored `TerminalInfo.command` is display only, never run. A restored `running` record with a command and no preset comes back `exited(127)`.
- Setup terminal (`openSetup`, ADR 0047): its command is the trusted config's at open, stored with no preset (restart = a plain shell, restore = `exited(127)`); its notices go to the hub before launch, never scanned. `waitForExit` waiters resume on exit, close and shutdown.
- Output -> `TerminalOutputHub` (byte-offset-addressed scrollback ring, bounded coalescing per-subscriber buffers), never `EventHub`/`ConversationHub`. Metadata in `Session.terminals` (`StateStore` publishes).
- OSC scanning happens only in the `PTYProcess` onOutput closure, never in `TerminalOutputHub.append` (seeded/restored scrollback must never be scanned). The alert handler runs on the reader thread: never block it.
- Terminal-printed text (#843): today only OSC 9/777 reaches the wire. Any new terminal-sourced string (OSC 0/2 title, OSC 7 cwd, foreground program, shell integration) must decode lossily, go through `DeviceName`/the sanitizer, and be length-bounded before it reaches state or the wire; never `String(validatingUTF8:)`/force-unwrap on terminal bytes.
- Mirrors (ADR 0049, #1385; read `docs/internals/terminals.md` Mirrors before changing them): every byte the hub gets also goes to `Entry.mirror`, in order. Only the process's own bytes that `hub.append` delivered to no subscriber are fed `answering: true`; daemon text and restored scrollback never are. A new path that writes to the hub goes through `appendOwn` (or feeds the mirror itself). After `init`, nothing touches `VTTerminal` off the mirror's queue; only process output (the reader thread) feeds `blocking`.
- `write(_:to:by:)` takes the connection's `Typist` (`../Person/AGENTS.md`).
- Tests: no real login shells (`FakeShell`); env for terminals in a checked-out worktree goes through `CoverageEnvironment.adding(to:)` (#421).
