# MenuBar supervisor + daemon shutdown (daemon side)

App side (helper app, banner, Start Daemon): `apps/mac/AGENTS.md`.

- `percolatord --menu-bar <path>` (`DaemonArguments`, split form only): `MenuBarSupervisor` starts the helper via `ManagedProcess` after `Daemon.start()`; relaunches an unexpected exit after 1 s doubling to 60 s (back to 1 s after 60 s up); logs a missing path once and gives up; stops it at shutdown (SIGTERM, group SIGKILL after 2 s) so it quits with the daemon. Daemons without the flag (`swift run`, `TestDaemon`, VM) never spawn one.
- Helper exit `versionMismatchExitCode` (76, `EX_PROTOCOL`; `MenuBarHelperModel` and `MenuBarSupervisor` each define it under that name): supervisor logs once and stops relaunching until the daemon restarts.
- `embed-daemon.sh` writes LaunchAgent `ProgramArguments = [percolatord, --menu-bar, <name>.app/Contents/MacOS/<name>]` (relative to `percolatord`'s dir).
- `daemon.shutdown` (protocol 36, local-only; `DaemonShutdownParams.restart`, missing = quit): answers, publishes `daemon.stopping {restart}` to local connections (`StateStore.publishNotice`), runs `ShutdownCoordinator.requested(restart:)` after 300 ms grace from the notice (`defaultRequestGrace`): same bounded stop as a signal, then exit 0 (quit; launchd keeps job stopped) or 75 (restart; respawned). Second request while one runs = no-op. Daemon without a handler (tests, embedded) refuses it. Handler files: `ShutdownCoordinator.swift`, `Server/ShutdownRequests`.
- `LiveWork` (Protocol) counts running terminals/busy agents for version-mismatch details (local socket only; remote connections get versions only: `VersionGate`, handler checks adopted `Hello.transport`).
