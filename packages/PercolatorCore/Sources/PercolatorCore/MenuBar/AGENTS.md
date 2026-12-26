# MenuBar supervisor + daemon shutdown (daemon side)

App side (helper app, banner, Start Daemon): `apps/mac/AGENTS.md`. Read `docs/internals/menubar.md` before changing `MenuBarSupervisor`, the LaunchAgent arguments, `daemon.shutdown`/restart, or `LiveWork`.

- `MenuBarSupervisor` relaunches EVERY helper exit; a missing/non-executable path is the ONLY give-up. The helper lives as long as its daemon (#1165): never add an exit status the supervisor gives up on; a version mismatch never quits the helper.
- `daemon.shutdown` is local-only; quit exits 0 (launchd keeps the job stopped); restart = `LaunchdSelfRestart` kickstart, exit 75 only as fallback. Second request while one runs = no-op.
- `InstalledDaemon.switchIfNeeded` stays the FIRST thing in `percolatord`'s `main` (before any state, socket or signal handler): launchd may start any copy of the app (#1611).
- `LiveWork` details in version-mismatch answers go to the local socket only; remote connections get versions only (`VersionGate`).
