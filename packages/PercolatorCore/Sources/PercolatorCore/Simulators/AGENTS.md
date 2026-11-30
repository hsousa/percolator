# Simulators (`Simulators/`, #24)

Wire: `packages/PercolatorProtocol/AGENTS.md` (`simulator`, video lane). Only the daemon runs `simctl` or `percolator-sim-worker` (`../PercolatorSimWorkerKit/AGENTS.md`). Agent tools: `percolator-mcp` `simulator_*` (`../../PercolatorMCPKit/AGENTS.md`).
Worker ships at `Contents/Helpers` next to `percolatord`; none next to the daemon (`SimWorkerExecutable.url` nil) → `UnavailableWorker`, else `SimWorkerClient`.
DEBUG-only UI-test overrides (`SimulatorOverride`; empty/non-executable path or Release → nil): `PERCOLATOR_SIMCTL`, `PERCOLATOR_SIM_WORKER`, `PERCOLATOR_DEVICE_CHROME_ROOT`, `PERCOLATOR_DEVICE_TYPES_ROOT`. `SimulatorOverride.current()` returns opaque `SimulatorOverrides` → public `Daemon(…, simulators:)`. Fakes: `apps/mac/UITests/Support/FakeSimulator.swift` (iOS lane copy: `PercolatorUIHarnessKit/FixtureSimulator`).

## Invariants

- Udid validation (`SimulatorIDValidator`, default canonical UUID, else `invalidRequest`) on boot/shutdown/attach/control/screenshot/app/erase; input requires an attached udid instead. Tests inject `validateLoose` (`Support/LooseSimulatorID.swift`).
- Worker token (`workerTokens[udid]`) re-checked after every await that touches a worker (rotate, fold, ring, attach, control location); changed → nothing recorded, `simulatorUnavailable` "detached while …".
- Hold check (input/button/rotate/recover/uiTree/text/fold): attached udid and, when it has holders, the caller holds it under ANY session; a no-holder `attach(_:)` takes anyone's; else `simulatorNotAttached`. `app`, `boot`, `shutdown`, `control`, `erase` need no hold.
- `teardown(udid)` (behind forced `detach`, `shutdown`, `erase`, warm expiry, zero-grace last release) clears holds, seq keys, settings, location, capabilities, folds, tail, ring, stops worker; never reports a change. `shutdown` tears down BEFORE `simctl shutdown`. `shutdownAll` closes the service (later attach throws).
- `setOnChange` fires once at the end of each successful state-changing op (wire attach, release, detach, control, button, rotate, erase, recover, boot, shutdown, late AX landing); internal `teardown` never reports. Daemon hook is fire-and-forget (`hub.nudge()`).
- Never put `--` in simctl argv (`location set -- -12.5,3` fails; plain argv, no shell). Xcode 27 simctl ignores `-` stdout target for screenshots.
- Worker: never cancel a `send` to bound a slow op (wait instead; a cancelled send makes the next request look wedged). `SimWorkerTimeouts` must exceed the kit's worst cases (`budgetsCoverTheWorkersOwnWorstCase`). `deviceStates()` never says hello.
- Rotation: a foldable's picture turn (`folds.pictureDegrees`) is NEVER written to `orientations` (replaying it rotated a real device); `pose` events never touch `orientations`.
- Ring: `ringStop` precedes every new `ringStart` (warm wake awaits `waking[udid]`); replies ordered by `ringRequests` counters, NOT epoch.
- Worker replies out of range (`uiTree` coords, counts) refuse the whole reply, never clamp.
- Video lane: `detach` cancels AND awaits the pump before stopping encoders; a stalled send stops that subscriber only, never the connection (would kill terminals). Routing never drops a connection for garbage/foreign stream ids.

## Read `docs/internals/simulators.md` before changing
simctl runner limits; controls; worker timeouts/wedge/crash/fuse; ring, holds, warm grace, rotate/fold, input batching, read-back; device frames; agent ops limits; video lane encoder/pump/watchdog; state push; screenshot (`--display`, full-capture cache), `app` validation.

## Ownership (#1017, ADR 0027; `SimulatorOwnership`)

- Registry, ensure locks, leases, expiry: only through `xcslot sim … --json` (#1060, `SimulatorRegistry`: `XcslotSimRegistry` = bundled binary, store env; none bundled = no answer; tests `FakeSimRegistry`, `Daemon(simulatorRegistry:)`). Never a file under `XCSLOT_HOME` (`LayeringGuardTests`). No answer / unreadable reply = nothing known (no owner, nothing expired or shut down). A scripted simctl (`Daemon(simctl:)`, `PERCOLATOR_SIMCTL`) gives xcslot a missing `XCSLOT_XCRUN` unless one is set (`XcslotHome.simRegistry`): never a real device.
- Owned = registered with `worktree` == the session root `CheckoutEnvironment.checkout` gives (= `XCSLOT_CHECKOUT`), from `sim list --inside <root> --registry`. `simulator.list` sets `ownedBySession` per request (never on `SimulatorState` pushes); unreadable registry -> none.
- `simulator.ensure{type?}` = `sim ensure --private --label <label> --worktree <root> [--type]` with `XCSLOT_SIM_ENSURE_WAIT=30` (both names) and the session's resolved Xcode as `DEVELOPER_DIR` (`XcodeChoices`, #1065: the sim is on a runtime its builds' Xcode runs; none chosen = xcslot's rules), in an unstructured task (xcslot registers what it creates). `ownedElsewhere` -> "belongs to <owner>; pass the udid of another simulator", other xcslot errors verbatim, all `simulatorUnavailable`. Global `xcslot.simIsolation` off -> `invalidRequest`; unknown/archived session `notFound` (neither asks xcslot).
- Tools read the isolation setting from `hostSettings`: a tool connection gets it redacted to `xcslotSimIsolation`, in the welcome and on `host.settings` (`ToolScope.redacted`; nothing else host-level may join it).

## Idle shutdown (#1018, ADR 0027; `SimulatorIdleShutdown`)

- The daemon's, from `start` to `stop`: checks every 60 s (injected clock), one `sim list --registry` (no `simctl`; the service lists booted devices). Shuts down only a booted device whose registry entry has a `name`, never another, after `xcslot.simIdleShutdownMinutes` (default 20, 0 = off) unused = list's `leased == false` (nil = held) AND no service hold or attach under way AND no unarchived session's simulator tab shows it AND no other daemon holds or shows it. A new thing that uses a device joins that test and the expiry one (`../Disk/AGENTS.md`). A booted private (`ptr-`) device untouched 1 h -> `sim expire` (xcslot records its use, #1019), also while off.
- Shutdown = `shutdownIfUnused(udid:powerOff:)` (the normal `shutdown`, with the hold check before `teardown` (no suspension between) and again before the power-off), the power-off = `sim expire --shutdown <udid>` (xcslot re-checks booted + lease under the name lock; not `shutDown` = refused after the teardown, retried at the next check; a service failure waits a full period), under an exclusive use claim.
- Shared use (#1029, `SimulatorUses` over Core `SimUseStore`, daemon state `<home>/simulators/uses/`, #1060; this home's daemons only): every daemon holds a shared lock per device it holds, is attaching or shows in a tab, also with idle shutdown off. A new in-use source feeds `SimulatorUses.set` (synchronously with its change), never only the local test. Root set at `Daemon.init`; each idle check `refresh`es (a lock a claim refused is taken again).

## Daemon gate

- Every `simulator.*` request must name a session (`Request.simulatorSessionID`); nil → `invalidRequest` (fails closed). A new `simulator.*` case must be added to that switch (`ToolScopeRoutingTests.everySimulatorRequestNamesItsSession`).
- `simulatorRefusal`: remote without `sub session:<id>` → `notSubscribed`; screenshot `attachTo` agent outside the session → `notFound`; no attachment service → `unavailable`.
- Tool-scoped (`.tool`): `RequestHandler.allowsSimulator` allowlist (list, boot, shutdown, attach, detach, input, button, control, screenshot, uiTree, app, text, fold, openTab, frameImage, ensure) with `simulatorSessionID == scope.sessionID`; everything else denied (subscribe, unsubscribe, recover, rotate, erase, setTabDevice, screenshot.read). Tool attach holds without a ring; devices are host-wide, so attaching a udid held elsewhere makes it a holder too. New wire method ⇒ update the allowlist and `ToolScopeRoutingTests`.

## Tests

- `RoutingSimctl` (exact argv) over `FakeSimctl` queue when a test wire-attaches/controls (read-back runs 3 extra getters); real-VideoToolbox suites need `.videoToolboxExclusive` + `.serialized`, decode via `RoundTrip.decodeOffPool`. Warm grace: `.zero` = immediate teardown (tests asserting immediate stop pass it); model `SimulatorWarmGraceTests`. Opt-in real suites: `PERCOLATOR_REAL_SIMULATOR=1`, `PERCOLATOR_SIM_FPS=1 [PERCOLATOR_SIM_UDID]` (an existing udid is never shut down), `PERCOLATOR_TEST_REAL_CHROME=1`.
