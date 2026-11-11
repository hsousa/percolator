# PercolatorSimWorkerKit / percolator-sim-worker

Per-simulator worker supervised by the daemon (`Simulators/AGENTS.md`, `SimWorkerClient`); imports only Apple frameworks (Foundation, CoreGraphics, IOSurface, XPC, CryptoKit, ObjectiveC, Darwin, Synchronization), no Percolator module (`LayeringGuardTests` checks the latter). No SwiftPM `resources:` (binary ships alone): embed text assets as Swift string literals. Embedded/signed by `apps/mac/Scripts/embed-daemon.sh` into `Contents/Helpers`; `scripts/release.sh` refuses an app without it.

## Wire / loop
- NDJSON, one reply per request line, plus id-less event lines (`pose`). `WorkerRequest/WorkerReply` duplicate Core's `SimWorkerRequest/Reply/Event` (`WorkerWireCompatibilityTests`); `RingConstants` duplicates Protocol `SimulatorRingLayout` (`RingLayoutCompatibilityTests`). Change both sides.
- stdout = replies + events only, all via one `ReplyWriter`; logs to stderr. `main` must call `ReplyChannel.standardOutputForReplies()` FIRST, before anything dlopens (private frameworks print to fd 1; it dups fd 1 to a private CLOEXEC fd and points fd 1 at stderr). Encoder: sortedKeys + `withoutEscapingSlashes` (base64 `/` stays 1 byte).
- Requests run ONE at a time, replies in arrival order: a slow op delays the rest (daemon budgets must exceed the worst cases below). `maxQueued` 64, beyond that immediate out-of-order `ok:false` "worker busy". stdin EOF: drain `eofGrace` 500 ms, then abandon handlers and `exit(0)`: handlers must be cancellable/non-blocking.
- `WorkerOpTable`: `registering`, `probing`, `hooking(prepare:reasons:)`; builders (`withHID`, `withFold`, ...) carry shared cells (`OrientationCell`, `FoldState`). Built-in `hello` -> `{capabilities (sorted csv), xcode, reason.<cap>}`; capability names only from `Capabilities.names`. A new capability needs: probe, name in `Capabilities.names`, optional `reason.*`, and the daemon side.
- `WorkerOpTable(resolver:)`: developer dir + dlopen'd frameworks resolved once (`Lazy`) on first hello/op. `DeveloperDirectory.shared` = one `xcode-select -p` per process; pass it everywhere.
- `ProcessCommandRunner` (`CommandRunning`): posix_spawn, no shell, env = `DEVELOPER_DIR` only, own process group, fds 0/1/2 only; deadline/cancel SIGTERM then SIGKILL after `killGrace` 2 s. Children in `ChildRegistry`; `WorkerExit.cleanUp` (SIGTERM, stdin EOF) SIGKILLs them + `RingRegistry.closeAll()`. Blocking calls via `runBlocking`, never the cooperative pool.


## Invariants (every change)
- Op worst cases (`fold` 41 s, `hello` 50 s, HID deadlines, AX compile/spawn) must stay under the daemon's `SimWorkerTimeouts`; changing either side re-checks `budgetsCoverTheWorkersOwnWorstCase`.
- Frames are always the PORTRAIT surface; ring header orientation is ALWAYS 0; touch/uiTree coords are in the DISPLAYED orientation. The worker cannot read device orientation (restarts portrait): the daemon replays it.
- Ring readers MUST check `fstat size >= totalSize`; writer uses dlsym'd `__shm_open` (variadic). Publish order (seq odd -> copy -> seq even -> orientation -> latest -> frameCounter) is load-bearing.
- HID: legacy `SimDeviceLegacyHIDClient`/Indigo builders do NOTHING (use the remote-HID feature lookup); deallocate the mach send right on every path; digitizer target = plain screen id. A failed text send releases pressed keys in reverse.
- AX helper: `dlsym` names carry ONE leading underscore; resolve all symbols before any write; colorFilter ordering is load-bearing.
- Fold pose reads are never awaited by a look; foldable rotate never uses Purple.

## Read `docs/internals/sim-worker.md` before changing
AX helper build/cache/exit codes, colorFilter order; `frame`/ring/pump modes; private API call paths (framebuffer, HID XPC, Purple rotation, probes); HID op args, deadlines, `HIDController` tickets; `uiTree` limits; fold state, hinge wire bytes, foldable rotate, guest pose, pose events.

## Tests
- Real binary: Core `SimWorkerClientRealBinaryTests`; live opt-in `RealSimulatorTests`, `RealSimulatorFPSTests`. Pure wire files (`HIDWire`, `KeyboardWire`, `HingeWireTests`) are byte-tested: change the bytes only with a capture. Manual `text` check: focus a field first (touch down, ~150 ms, up, ~1 s gap).
