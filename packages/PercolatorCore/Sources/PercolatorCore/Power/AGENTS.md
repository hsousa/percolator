# Power (daemon): keep the Mac awake while agents work (#714)

- ONE assertion per daemon (`KeepAwake` actor over `PowerAssertion`), `kIOPMAssertionTypePreventUserIdleSystemSleep` only: never the display, never lid/clamshell (`PreventSystemSleep`), never a `caffeinate` child.
- What counts = `KeepAwake.isWorking` (THE rule): `.creating`, or an agent with `turn == .running` or `runningTasks > 0`; a `.waiting` turn never does. A working merge queue (`setLanding`, #1590) and a running clone (`setCloning`, #1726) count too. xcslot jobs (`SlotMonitor.hasLiveJobs`) only extend a hold past the grace, never start one.
- Event-driven from the hub + seed (like `HostNotifier`); the only polling is the `slotRecheck` while a hold outlives its sessions, and `holdRetry` while a refused hold is still wanted. Setting off releases at once (no grace); `Daemon.stop` releases after the drain.
- Setting `host.keepAwake` (global only, default on, `HostSettings.keepAwake`). Only the public `Daemon.init(keepAwake: true)` (percolatord) takes a real assertion; test and fixture daemons pass none. Tests: `Tests/PercolatorCoreTests/Power/` with `FakePowerAssertion` + `ManualClock`.
