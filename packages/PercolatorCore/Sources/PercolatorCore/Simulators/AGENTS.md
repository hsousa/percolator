# Simulators (`Simulators/`, #24)

Wire: `packages/PercolatorProtocol/AGENTS.md` (`simulator`, v60). Only the daemon runs `simctl` or the worker.
`percolator-sim-worker` (`../PercolatorSimWorkerKit/AGENTS.md`: hello, frame, touch/button/rotate/orientationSet, axSet/axGet/axStatus) ships at `Contents/Helpers/percolator-sim-worker` next to `percolatord` (`embed-daemon.sh`, hardened-runtime checked by `release.sh`). Production gets `UnavailableWorker` only while no binary sits next to the daemon (`SimWorkerExecutable.url` nil, e.g. a bare `swift run` without building it); otherwise `SimWorkerClient`.
Not yet wired: `simulator` state event, layout surface, client/UI, MCP tools.

## Composition

- `Daemon.swift`: `SimulatorService(simctl: ProcessSimctlRunner(), workerFactory:, attachments: attachmentService, validator: simulatorIDValidator)` (`Daemon.init(simulatorIDValidator:)`, default `validateUUID`; `DaemonSimulatorTests` covers the default). Factory: `SimWorkerExecutable.url` nil → `UnavailableWorker`, else `SimWorkerClient(executable:udid:)`. `Daemon` drain calls `shutdownAll()` before the server drains (stops workers, clears input state). `shutdownAll` closes the service: a later `attach` throws `simulatorUnavailable`; single-udid `detach`/`shutdown` are unaffected.
- `SimulatorService` (actor): list/boot/shutdown → `SimulatorProvider`; control → `SimulatorControlService`; attach/detach/input/screenshot itself. `WorkerRegistry` (NSLock udid→`SimWorking`) is the single source of truth for attached devices and is read synchronously by the control service. `SimulatorAttaching` = `AttachmentService`.
- `SimulatorProvider` (actor, concrete; no device-provider protocol): iOS only (runtime name must start `iOS`).
  - `devices()`: drops `isAvailable == false`; runtimes newest first; within a runtime booted first, then by name, then udid.
  - `runtimeName`: `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → `iOS 27.0`.
  - `boot`/`shutdown` treat "current state: Booted" / "current state: Shutdown" stderr as success.

## simctl

- `SimctlRunning` protocol; `ProcessSimctlRunner` runs `/usr/bin/xcrun simctl <args>`.
- Deadline 30 s: SIGTERM, SIGKILL after 2 s. Stdout cap 16 MiB: exceeding it throws `SimctlError.outputTooLarge`, never a truncated result. Stderr kept to 4096 bytes. Blocking I/O on GCD, not the cooperative pool.
- `SimctlError`: `failed(status,message)`, `timedOut`, `xcrunMissing`. Cancellation kills the child and throws `CancellationError`.
- Provider/control/screenshot map these to `simulatorUnavailable` with the stderr text (or a fixed message).
- Udid validation: `SimulatorIDValidator` injected into provider, control service, `SimulatorService` (and `Daemon(simulatorIDValidator:)`); default `SimulatorProvider.validateUUID` = canonical UUID only, else `invalidRequest` "Not a simulator id". Tests inject `validateLoose` (defined in `Tests/.../Support/LooseSimulatorID.swift`, not in sources; UUID or 1–36 hex/`-` chars not starting with `-`, for `A1`-style fixtures); Applied to boot, shutdown, attach, control, screenshot. Input does not revalidate: it requires an attached udid.

## Controls (`SimulatorControlService`)

- `apply`: validate udid → `plan` (value checks, `invalidRequest` "Invalid <what> value") → FIFO turn per udid → `Task.checkCancellation()` → run.
- Turn ownership: `release` hands the turn straight to the first waiter; a cancelled queued caller still receives its turn and passes it on without running. Control and input are separate queues.
- simctl routes:
  - `appearance` light|dark → `ui <udid> appearance`
  - `contentSize` → `ui <udid> content_size`; value must start with an ASCII letter, then ASCII letters or `-`
  - `increaseContrast` on|off → `ui <udid> increase_contrast enabled|disabled`
  - `locationSet` `"lat,lon"` (|lat|≤90, |lon|≤180) → `location <udid> set` with the value rebuilt as `%.6f,%.6f` from the parsed doubles. Verified on a scratch device (iOS 26.5, Xcode 27): `set -12.5,3` succeeds; `set -- -12.5,3` FAILS ("Invalid latitude,longitude pair: --"), so never insert `--`; `locationClear` → `location <udid> clear`
- worker routes: `reduceMotion`, `reduceTransparency`, `buttonShapes`, `voiceOver` (value on|off, passed raw); `colorFilter` none|grayscale|protanopia|deuteranopia|tritanopia; `liquidGlass` clear|tinted. Request: `axSet` with `args {key: setting rawValue, value}`.
- Worker absent: `simulatorUnavailable` "needs the simulator worker and the Xcode iOS Simulator SDK". Worker reply `ok:false`: `simulatorUnavailable` with the worker's message.

## Worker supervision (`SimWorkerClient`, `SimWorking`)

- Child: `percolator-sim-worker <udid>`, env empty, cwd `/`. `ManagedProcess`: max line 32 MiB, output high-water 64 MiB.
- Channel: NDJSON (not `FrameCodec`). Request `{id, op, udid, args: [String:String]}` (`id`, `udid` set by `send`). Reply `{id, ok, message?, result?}`, matched by `id`. Replies from an older launch generation are dropped.
- Ops in use: `hello` → `result.capabilities` (comma list; cached per launch: cleared on `stop` and on a crash, so the relaunched child re-hellos; called by `SimulatorService.attach` and `capabilities(udid:)`), `axSet {key,value}`, `touch {phase,x,y,pointer}`.
- Per-op reply budget (`SimWorkerTimeouts`, init `timeouts:`): `hello` 90 s (dev dir 10 s + 3 SDK probes × 10 s), `axSet`/`axGet`/`axStatus` 180 s (cold compile 120 s + spawn 30 s), everything else 30 s (`standard`); `SimWorkerClientTests.budgetsCoverTheWorkersOwnWorstCase` pins them against the kit's constants. `frame` `timeoutMs` > 25000 (`maxFrameTimeoutMs`) is clamped (`prepared`) so the worker answers first. The worker is serial: a request queued behind a slow one can time out. Timeout fails `simulatorUnavailable` "timed out", child kept.
- Wedge recovery: `wedgeLimit` (3) consecutive wedge signals for one op terminate the child → crash path (relaunch once, then fuse). Signal = a request timeout with no earlier-sent request still pending (queued behind a slow axSet ≠ wedge), or an ok:false reply "framebuffer busy" / "hid timed out" (`wedgeMessages`). An ok reply of that op resets its count; counts reset per launch. A cancelled `send` may still reach the worker and run (its write is in flight). Task cancellation of a `send` removes its pending entry and throws `CancellationError` (`pendingCount`/`timeoutCount` test seams; a `send` from an already-cancelled task throws `CancellationError` before launching). Concurrent sends are not ordered on the pipe (one write task each); replies match by `id`, never rely on order. Writes run off the actor (`@concurrent`) with a 5 s deadline (`writeTimeout`, `ManagedProcess.write(_:deadline:)` throws `writeTimedOut`); a timed-out write fails that request "write failed" and terminates the child (crash path fails the rest).
- A failed launch (spawn throws) counts as a crash (`registerCrash`): first → `restarting`, second → `fused`.
- Lazy relaunch: nothing runs in the background; `send` relaunches. Status: `stopped | running | restarting | fused`.
- Crash: in-flight requests fail `simulatorUnavailable` "crashed". First crash → `restarting`, relaunch after `restartDelay` (1 s from the crash). A second crash before `healthyUptime` (60 s) → `fused`: `workerFuse` "stopped after repeated crashes" until `recover()` (`SimulatorService.recover(udid:)`; no `simulator.recover` wire request exists yet, so nothing in the daemon calls it). Healthy uptime resets the budget.
- `stop()`: idempotent and final (`closed`): every later `send`/`capabilities`, incl. a `send` sleeping in `.restarting`, throws `simulatorUnavailable` "The simulator worker was stopped" and never relaunches; `recover()` clears only a tripped fuse. Generation bump; in-flight fail `simulatorUnavailable` "stopped"; child terminated. A fused client stays fused across `stop()`.
- `SimWorkerExecutable.url` = `BundledExecutable.locate("percolator-sim-worker")`, resolved once per process; the binary is meant to ship next to `percolatord`.
- `SimWorking` = `send`, `status`, `stop`, `capabilities`, `recover`. `UnavailableWorker`: every `send` throws `simulatorUnavailable` "isn't installed"; status `stopped`; `stop()`/`recover()` no-op; `capabilities()` empty set.

## Attach, input, screenshot (`SimulatorService`)

- `attach`: validate; closed → throws; no-op if already attached. An attach in flight for the udid (`attaching[udid] = (token, task)`) is joined: a second caller awaits the same task, so one factory call, one child. The task: worker from factory, then hello (`worker.capabilities()`): failure stops that worker and rethrows with nothing registered (unavailable worker = empty set, not an error). After the hello suspension the token must still be current and the service open, else the worker is stopped and attach throws `simulatorUnavailable` ("detached while attaching" / "shutting down"). `detach`/`shutdown` (shutdown calls detach first) clear the udid's token, `shutdownAll` all of them. Then registers, stores `capabilities(udid:)`, `lastInputSeq[udid] = 0`.
- `capabilities(udid:)` (async): asks the attached worker's `capabilities()` (cached hello, no I/O while it runs; a crashed worker re-hellos on relaunch, so a changed set is picked up) and stores it; empty when unattached or the hello throws (fused/stopped/timed out).
- `recover(udid:)`: forwards to the attached worker's `recover()` (no-op if unattached or not fused).
- `detach`: clears seq, capabilities and input tail, removes and stops the worker. `shutdown` detaches first, then runs `simctl shutdown`, so a failed shutdown still leaves nothing attached.
- `input`:
  - Requires an attached udid, else `simulatorUnavailable` "Attach the simulator before sending input".
  - Batch validated first: ≤64 events (`maxEventsPerBatch`); x, y in 0...1; pointer 0 only (`maxPointer` 0: the worker is single-touch, refuses ≠0 "multi-touch not supported"); else `invalidRequest`.
  - Then `seq`: `seq <= last` is silently ignored (reply still success). Consumed once the batch validates; a failed batch is not retried.
  - Per-udid task chain: each batch awaits the previous batch's task result, so batches never interleave.
  - Each event → `touch {phase, x, y, pointer}`, coordinates `%.6f`. After the first failure, only `up` events are still sent; the first error is thrown.
- `screenshot`: validate → `simctl io <udid> screenshot --type=png --display=primary <tmp>/screenshot.png` in a fresh 0700 `percolator-sim-shot-<uuid>` temp dir (created off the actor), read back (≤64 MiB `maxCaptureBytes`, else "simctl output was too large"), dir always removed. Xcode 27 simctl ignores the `-` stdout target (writes a file named `-` into its cwd: `/` under launchd fails). `--display=primary` (verified live: iPhone 17 Pro 1206x2622 = default display; iPhone Duo, iOS 27.1: without it simctl fails "Cannot choose between 2 displays", `primary` = the 1398x2034 screen, never the 2007x2853 `primary-1`; `--display=internal` matches both and still fails). No file written → "didn't return a PNG image". Failure → `simulatorUnavailable` "Couldn't capture the simulator screen" (cancellation and `outputTooLarge` keep their own errors). PNG signature (8 bytes) required, else "didn't return a PNG image". With `attachTo`: `AttachmentService.ingest` with name `Simulator yyyy-MM-dd at HH.mm.ss.png` (local time), mime `image/png`; returns `attachmentID`. The PNG is always returned to the client, but `SimulatorScreenshot.png` is the original only up to `AttachmentLimits.maxReadBytes` (8 MiB): larger captures are re-encoded as a smaller PNG (`ImageNormalizer.encode`, `allowJPEG: false`, long edge ≤4096; else `simulatorUnavailable` "too large to return") so base64-in-JSON fits the 16 MiB frame; the attachment always keeps the full-resolution bytes.

## Attachments

- `AttachmentService.ingest(data:name:mimeType:agent:)` (`Agents/Attachments/`): location from the agent's session; disk-space check; written to `.uploads/` (0600) off the actor (`@concurrent writeUpload`), (writer is the injectable `writeStaged`; a failed write removes the temp file), then `finish` (SHA-256 id, kind classified from the bytes; no kind parameter). Same bytes → same id (dedup).

## Daemon gate

- `Request.simulatorSessionID` (`Server/DaemonServer+Remote.swift`): session named by every `simulator.*` request. Fails closed: the read-loop arm matches on `method.hasPrefix("simulator.")`, and a `simulator.*` request with a nil session is refused `invalidRequest` (never ungated). New `simulator.*` case ⇒ add it to that switch (`ToolScopeRoutingTests.everySimulatorRequestNamesItsSession` enforces).
- `DaemonServer` → `simulatorRefusal` (`Server/DaemonServer+Attachments.swift`), before `RequestHandler`:
  - remote connection (`kind.isRemote`) without `sub session:<id>` on the connection → `notSubscribed`. Local connections need no topic.
  - screenshot with `attachTo` whose agent isn't in that session → `notFound`.
  - no attachment service → `unavailable`.
- `RequestHandler.handleSimulator`: nil `simulators` → `simulatorUnavailable`.
- Tool-scoped (`.tool`) connections: `allows` never names a simulator request; all are denied (`toolScopedConnectionsAreDeniedEverySimulatorRequest`, `ToolScopeRoutingTests`).

## Tests (`Tests/PercolatorCoreTests/Simulators/`, `Support/`)

- `FakeSimctl` (`SimctlRunning`): queue of responses, failures, or a script; records argv in `calls`; empty queue returns empty data. `io <udid> screenshot … /abs/file`: writes the response to that file (stdout empty, like Xcode 27) and records path + parent dir mode in `screenshotTargets`.
- `FakeSimWorker`: writes a `#!/bin/zsh -f` script (no user startup files) named `percolator-sim-worker` into a temp dir. Extracts id/op/key/value per line with zsh parameter expansion (no python). `neverReads` sleeps without reading stdin. `hello` → capabilities; `axSet` → logged to a file; `crashOnOp` exits 9; `hangOnOp`/`hangOnOps` never reply; `frame` → ok, or ok:false "framebuffer busy" when args carry `busy=1`; other ops → `ok:false`.
- `StubWorker` (actor `SimWorking`; empty capabilities unless set, `setCapabilities`/`setFailingHello` change later hellos, no-op recover): records requests; `failingPhases` throws on those touch phases; `holdFirstTouch` suspends the first touch until `release()`; `holdCapabilities` suspends hello until `releaseCapabilities()` (`waitUntilHelloHeld()`).
- `GatedSimctl` (file-private, `SimulatorControlServiceTests.swift`): parks calls per udid for FIFO tests.
- `SimWorkerClientRealBinaryTests` runs the built `percolator-sim-worker` (hello, unknown op, stop; cancelled if not built; `PERCOLATOR_SIM_AX_CACHE` = temp dir via `SimWorkerClient(environment:)`, so hello's background compile never touches the user cache); `WorkerWireCompatibilityTests` pins the kit's wire structs to `SimWorkerRequest/Reply`.
- `swift test` uses no real simulator. Wire/remote coverage: `Remote/RemoteSimulatorTests.swift`, `AttachmentIngestTests`.
- `RealSimulatorTests` (opt-in, `PERCOLATOR_REAL_SIMULATOR=1 scripts/test.sh PercolatorCore --filter RealSimulator`, ~2-3 min; skipped otherwise): `simctl create`s its own device (iPhone 17 Pro on the newest runtime that takes it, else newest iPhone types; never touches other devices), boots, drives the real worker through `SimWorkerClient` (hello has framebuffer; frame BGRA = `SimulatorService.screenshot` size; touch down/up; axSet/axGet reduceMotion; axSet+axGet every colorFilter value then none; `SimulatorControlService` appearance dark/light read back with `simctl ui <udid> appearance`), always stops the client, shuts down + deletes it in a detached task (also on failure and when `.timeLimit` cancels the test).
