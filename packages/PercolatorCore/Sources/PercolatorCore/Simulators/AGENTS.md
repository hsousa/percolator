# Simulators (`Simulators/`, #24)

Wire: `packages/PercolatorProtocol/AGENTS.md`. Only the daemon runs `simctl` or `percolator-sim-worker` (`../PercolatorSimWorkerKit/AGENTS.md`). Agent tools: `../../PercolatorMCPKit/AGENTS.md`.

## Invariants

- DEBUG-only override env vars (`SimulatorOverride`: `PERCOLATOR_SIMCTL`, `PERCOLATOR_SIM_WORKER`, ...) are nil in Release; never honour them there.
- Udid validation (`SimulatorIDValidator`, canonical UUID, else `invalidRequest`) on boot/shutdown/attach/control/screenshot/app/erase; input requires an attached udid.
- Worker token (`workerTokens[udid]`) re-checked after every await touching a worker; changed -> nothing recorded, `simulatorUnavailable` "detached while ...".
- Hold check (input/button/rotate/recover/uiTree/text/fold): attached udid and, when it has holders, the caller holds it under ANY session; a no-holder `attach(_:)` takes anyone's; else `simulatorNotAttached`. `app`, `boot`, `shutdown`, `control`, `erase` need no hold.
- `teardown(udid)` (forced `detach`, `shutdown`, `erase`, warm expiry, zero-grace last release) clears holds, seq keys, settings, location, capabilities, folds, tail, ring, stops worker; never reports a change. `shutdown` tears down BEFORE `simctl shutdown`. `shutdownAll` closes the service.
- `setOnChange` fires once at the end of each successful state-changing op (wire attach, release, detach, control, button, rotate, erase, recover, boot, shutdown, late AX landing); internal `teardown` never reports. Daemon hook (`makeBootedSimulators`) fire-and-forget: state hub and booted inventory `nudge()`.
- Never `--` in simctl argv (plain argv, no shell). Xcode 27 simctl ignores `-` stdout target for screenshots.
- Worker: never cancel a `send` to bound a slow op (a cancelled send makes the next request look wedged). `SimWorkerTimeouts` must exceed the kit's worst cases (`budgetsCoverTheWorkersOwnWorstCase`). `deviceStates()` never says hello.
- A foldable's picture turn (`folds.pictureDegrees`) is NEVER written to `orientations`; `pose` events never touch it.
- Ring: `ringStop` precedes every new `ringStart` (warm wake awaits `waking[udid]`); replies ordered by `ringRequests` counters, NOT epoch.
- Out-of-range worker replies (`uiTree` coords, counts) refuse the whole reply, never clamp.
- Video lane: `detach` cancels AND awaits the pump before stopping encoders; a stalled send stops that subscriber only, never the connection. Routing never drops a connection for garbage/foreign stream ids.
- Registry/leases/expiry only through `xcslot sim ... --json` (`SimulatorRegistry`), never a file under `XCSLOT_HOME` (`LayeringGuardTests`); no/unreadable answer = nothing known (nothing expired or shut down). A scripted simctl gives xcslot a missing `XCSLOT_XCRUN` unless one is set: tests never reach a real device. Idle shutdown only ever powers off a booted device whose registry entry has a `name`, never another; `shutdownIfUnused` re-checks holds right before `teardown` (no suspension between) and before the power-off. A new in-use source for a device feeds `SimulatorUses.set` synchronously AND the idle-shutdown/expiry tests (`../Disk/AGENTS.md`) AND `BootedSimulators.reason`, which is also the evictability test (cap + memory reclaim, ADR 0044: only reason `idle` is evictable). Every automatic shutdown of an owned device goes through `OwnedSimulatorShutdown`, never a second path; eviction never touches an outside device.
- Tool connections get host settings redacted to `xcslotSimIsolation` (`ToolScope.redacted`); nothing else host-level may join it.
- Daemon gate: every `simulator.*` request names a session (`Request.simulatorSessionID`; nil -> `invalidRequest`); a new case joins that switch (`ToolScopeRoutingTests.everySimulatorRequestNamesItsSession`). Tool scope = `RequestHandler.allowsSimulator` allowlist AND `simulatorSessionID == scope.sessionID`; a new wire method updates it and `ToolScopeRoutingTests`.

Read `docs/internals/simulators.md` before changing: simctl runner limits; controls; worker timeouts/wedge/crash/fuse; ring, holds, warm grace, rotate/fold, input batching, read-back; device frames; agent ops limits; video lane; state push; screenshot, `app` validation; DEBUG override env vars (`SimulatorOverride`); ownership/`simulator.ensure` (#1017, ADR 0027); idle shutdown + shared use (#1018, #1029); booted inventory + samples (#1304); cap, memory reclaim, person shutdown (#1305); daemon gate/tool allowlist; simulator test fakes.
