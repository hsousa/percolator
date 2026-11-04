# Simulators (`Simulators/`, #24)

Wire: `packages/PercolatorProtocol/AGENTS.md` (`simulator`, v60). Only the daemon runs `simctl` or the worker.
No `percolator-sim-worker` target exists in `Package.swift`: production gets `UnavailableWorker` only while no `percolator-sim-worker` binary sits next to the daemon (`SimWorkerExecutable.url` nil); otherwise `SimWorkerClient`.
Not yet wired: `simulator` state event, layout surface, client/UI, MCP tools.

## Composition

- `Daemon.swift`: `SimulatorService(simctl: ProcessSimctlRunner(), workerFactory:, attachments: attachmentService)`. Factory: `SimWorkerExecutable.url` nil → `UnavailableWorker`, else `SimWorkerClient(executable:udid:)`. `Daemon` drain calls `shutdownAll()` before the server drains (stops workers, clears input state). `shutdownAll` closes the service: a later `attach` throws `simulatorUnavailable`; single-udid `detach`/`shutdown` are unaffected.
- `SimulatorService` (actor): list/boot/shutdown → `SimulatorProvider`; control → `SimulatorControlService`; attach/detach/input/screenshot itself. `WorkerRegistry` (NSLock udid→`SimWorking`) is the single source of truth for attached devices and is read synchronously by the control service. `SimulatorAttaching` = `AttachmentService`.
- `SimulatorProvider` (actor, concrete; no device-provider protocol): iOS only (runtime name must start `iOS`).
  - `devices()`: drops `isAvailable == false`; runtimes newest first; within a runtime booted first, then by name.
  - `runtimeName`: `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → `iOS 27.0`.
  - `boot`/`shutdown` treat "current state: Booted" / "current state: Shutdown" stderr as success.

## simctl

- `SimctlRunning` protocol; `ProcessSimctlRunner` runs `/usr/bin/xcrun simctl <args>`.
- Deadline 30 s: SIGTERM, SIGKILL after 2 s. Stdout cap 16 MiB: exceeding it throws `SimctlError.outputTooLarge`, never a truncated result. Stderr kept to 4096 bytes. Blocking I/O on GCD, not the cooperative pool.
- `SimctlError`: `failed(status,message)`, `timedOut`, `xcrunMissing`. Cancellation kills the child and throws `CancellationError`.
- Provider/control/screenshot map these to `simulatorUnavailable` with the stderr text (or a fixed message).
- `SimulatorProvider.validate(udid)`: canonical UUID, or 1–36 chars of hex and `-` not starting with `-`; else `invalidRequest` "Not a simulator id". Applied to boot, shutdown, attach, control, screenshot. Input does not revalidate: it requires an attached udid.

## Controls (`SimulatorControlService`)

- `apply`: validate udid → `plan` (value checks, `invalidRequest` "Invalid <what> value") → FIFO turn per udid → `Task.checkCancellation()` → run.
- Turn ownership: `release` hands the turn straight to the first waiter; a cancelled queued caller still receives its turn and passes it on without running. Control and input are separate queues.
- simctl routes:
  - `appearance` light|dark → `ui <udid> appearance`
  - `contentSize` → `ui <udid> content_size`; value must start with an ASCII letter, then ASCII letters or `-`
  - `increaseContrast` on|off → `ui <udid> increase_contrast enabled|disabled`
  - `locationSet` `"lat,lon"` (|lat|≤90, |lon|≤180) → `location <udid> set` with the value rebuilt as `%.6f,%.6f` from the parsed doubles; `locationClear` → `location <udid> clear`
- worker routes: `reduceMotion`, `reduceTransparency`, `buttonShapes`, `voiceOver` (value on|off, passed raw); `colorFilter` none|grayscale|protanopia|deuteranopia|tritanopia; `liquidGlass` clear|tinted. Request: `axSet` with `args {key: setting rawValue, value}`.
- Worker absent: `simulatorUnavailable` "needs the simulator worker and the Xcode iOS Simulator SDK". Worker reply `ok:false`: `simulatorUnavailable` with the worker's message.

## Worker supervision (`SimWorkerClient`, `SimWorking`)

- Child: `percolator-sim-worker <udid>`, env empty, cwd `/`. `ManagedProcess`: max line 32 MiB, output high-water 64 MiB.
- Channel: NDJSON (not `FrameCodec`). Request `{id, op, udid, args: [String:String]}` (`id`, `udid` set by `send`). Reply `{id, ok, message?, result?}`, matched by `id`. Replies from an older launch generation are dropped.
- Ops in use: `hello` → `result.capabilities` (comma list; cached until `stop`; no production caller yet), `axSet {key,value}`, `touch {phase,x,y,pointer}`.
- Lazy relaunch: nothing runs in the background; `send` relaunches. Status: `stopped | running | restarting | fused`.
- Crash: in-flight requests fail `simulatorUnavailable` "crashed". First crash → `restarting`, relaunch after `restartDelay` (1 s from the crash). A second crash before `healthyUptime` (60 s) → `fused`: `workerFuse` "stopped after repeated crashes" until `recover()` (no production caller yet). Healthy uptime resets the budget.
- `stop()`: idempotent and final (`closed`): every later `send`/`capabilities`, incl. a `send` sleeping in `.restarting`, throws `simulatorUnavailable` "The simulator worker was stopped" and never relaunches; `recover()` clears only a tripped fuse. Generation bump; in-flight fail `simulatorUnavailable` "stopped"; child terminated. A fused client stays fused across `stop()`.
- `SimWorkerExecutable.url` = `BundledExecutable.locate("percolator-sim-worker")`, resolved once per process; the binary is meant to ship next to `percolatord`.
- `UnavailableWorker`: every `send` throws `simulatorUnavailable` "isn't installed"; status `stopped`; `stop()` no-op.

## Attach, input, screenshot (`SimulatorService`)

- `attach`: validate; no-op if already attached; inserts worker from factory; `lastInputSeq[udid] = 0`.
- `detach`: clears seq and input tail, removes and stops the worker. `shutdown` detaches first, then runs `simctl shutdown`, so a failed shutdown still leaves nothing attached.
- `input`:
  - Requires an attached udid, else `simulatorUnavailable` "Attach the simulator before sending input".
  - Batch validated first: ≤64 events (`maxEventsPerBatch`); x, y in 0...1; pointer in 0...9 (`maxPointer`); else `invalidRequest`.
  - Then `seq`: `seq <= last` is silently ignored (reply still success). Consumed once the batch validates; a failed batch is not retried.
  - Per-udid task chain: each batch awaits the previous batch's task result, so batches never interleave.
  - Each event → `touch {phase, x, y, pointer}`, coordinates `%.6f`. After the first failure, only `up` events are still sent; the first error is thrown.
- `screenshot`: validate → `simctl io <udid> screenshot --type=png -`. Failure → `simulatorUnavailable` "Couldn't capture the simulator screen" (cancellation and `outputTooLarge` keep their own errors). PNG signature (8 bytes) required, else "didn't return a PNG image". With `attachTo`: `AttachmentService.ingest` with name `Simulator yyyy-MM-dd at HH.mm.ss.png` (local time), mime `image/png`; returns `attachmentID`. The PNG is always returned to the client, but `SimulatorScreenshot.png` is the original only up to `AttachmentLimits.maxReadBytes` (8 MiB): larger captures are re-encoded as a smaller PNG (`ImageNormalizer.encode`, `allowJPEG: false`, long edge ≤4096; else `simulatorUnavailable` "too large to return") so base64-in-JSON fits the 16 MiB frame; the attachment always keeps the full-resolution bytes.

## Attachments

- `AttachmentService.ingest(data:name:mimeType:agent:)` (`Agents/Attachments/`): location from the agent's session; disk-space check; written to `.uploads/` (0600), then `finish` (SHA-256 id, kind classified from the bytes; no kind parameter). Same bytes → same id (dedup).

## Daemon gate

- `Request.simulatorSessionID` (`Server/DaemonServer+Remote.swift`): session named by every `simulator.*` request. Fails closed: the read-loop arm matches on `method.hasPrefix("simulator.")`, and a `simulator.*` request with a nil session is refused `invalidRequest` (never ungated). New `simulator.*` case ⇒ add it to that switch (`ToolScopeRoutingTests.everySimulatorRequestNamesItsSession` enforces).
- `DaemonServer` → `simulatorRefusal` (`Server/DaemonServer+Attachments.swift`), before `RequestHandler`:
  - remote connection (`kind.isRemote`) without `sub session:<id>` on the connection → `notSubscribed`. Local connections need no topic.
  - screenshot with `attachTo` whose agent isn't in that session → `notFound`.
  - no attachment service → `unavailable`.
- `RequestHandler.handleSimulator`: nil `simulators` → `simulatorUnavailable`.
- Tool-scoped (`.tool`) connections: `allows` never names a simulator request; all are denied (`toolScopedConnectionsAreDeniedEverySimulatorRequest`, `ToolScopeRoutingTests`).

## Tests (`Tests/PercolatorCoreTests/Simulators/`, `Support/`)

- `FakeSimctl` (`SimctlRunning`): queue of responses, failures, or a script; records argv in `calls`; empty queue returns empty data.
- `FakeSimWorker`: writes a zsh script named `percolator-sim-worker` into a temp dir. Parses each line with `/usr/bin/python3`. `hello` → capabilities; `axSet` → logged to a file; `crashOnOp` exits 9; `hangOnOp` never replies; other ops → `ok:false`.
- `StubWorker` (actor `SimWorking`): records requests; `failingPhases` throws on those touch phases; `holdFirstTouch` suspends the first touch until `release()`.
- `GatedSimctl` (file-private, `SimulatorControlServiceTests.swift`): parks calls per udid for FIFO tests.
- `swift test` uses no real simulator and no real worker. Wire/remote coverage: `Remote/RemoteSimulatorTests.swift`, `AttachmentIngestTests`.
