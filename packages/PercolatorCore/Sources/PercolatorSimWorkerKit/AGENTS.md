# PercolatorSimWorkerKit / percolator-sim-worker

Per-simulator worker supervised by the daemon (`Simulators/AGENTS.md`, `SimWorkerClient`). No SwiftPM `resources:` (binary ships alone): embed text assets as Swift string literals. Embedded/signed by `apps/mac/Scripts/embed-daemon.sh` into `Contents/Helpers`; `scripts/release.sh` refuses an app without it.

## Wire / loop
- NDJSON, one reply per request line, plus id-less event lines (`pose`). `WorkerRequest/WorkerReply` duplicate Core's `SimWorkerRequest/Reply/Event` (`WorkerWireCompatibilityTests`); `RingConstants` duplicates Protocol `SimulatorRingLayout` (`RingLayoutCompatibilityTests`). Change both sides.
- stdout = replies + events only via one `ReplyWriter`; logs stderr; `main` calls `ReplyChannel.standardOutputForReplies()` FIRST, before anything dlopens (private frameworks print to fd 1).
- Requests run ONE at a time, replies in arrival order: a slow op delays the rest; handlers must be cancellable/non-blocking (stdin EOF abandons them after 500 ms). Blocking calls via `runBlocking`, never the cooperative pool.
- Subprocesses only via `ProcessCommandRunner` (no shell, env = `DEVELOPER_DIR` only, children in `ChildRegistry` so exit kills them). `DeveloperDirectory.shared` (one `xcode-select -p`): pass it everywhere.
- A new capability needs: probe, name in `Capabilities.names`, optional `reason.*`, and the daemon side.

## Invariants (every change)
- Op worst cases (`fold` 41 s, `hello` 55 s, HID deadlines, AX compile/spawn) must stay under the daemon's `SimWorkerTimeouts`; changing either side re-checks `budgetsCoverTheWorkersOwnWorstCase`.
- Frames are always the PORTRAIT surface; ring header orientation is ALWAYS 0; touch/uiTree coords are in the DISPLAYED orientation. The worker cannot read device orientation (restarts portrait): the daemon replays it.
- Ring readers MUST check `fstat size >= totalSize`; writer uses dlsym'd `__shm_open` (variadic). Publish order (seq odd -> copy -> seq even -> orientation -> latest -> frameCounter) is load-bearing.
- HID: legacy `SimDeviceLegacyHIDClient`/Indigo builders do NOTHING (use the remote-HID feature lookup); the pointer (`Pointer/`) lives as long as its connection, never send `removeService`; deallocate the mach send right on every path; digitizer target = plain screen id. A failed text send releases pressed keys in reverse.
- AX helper: `dlsym` names carry ONE leading underscore; resolve all symbols before any write; colorFilter ordering is load-bearing.
- Fold pose reads are never awaited by a look; foldable rotate never uses Purple.

Read `docs/internals/sim-worker.md` before changing: worker loop/process runner/op table; AX helper build/cache/exit codes, colorFilter order; `frame`/ring/pump modes; private API call paths (framebuffer, HID XPC, Purple rotation, probes); HID op args, deadlines, `HIDController` tickets; `uiTree` limits; fold state, hinge wire bytes, foldable rotate, guest pose, pose events.

## Tests
- Real binary: Core `SimWorkerClientRealBinaryTests`; live opt-in `RealSimulatorTests`, `RealSimulatorFPSTests`. Pure wire files (`HIDWire`, `KeyboardWire`, `HingeWireTests`) are byte-tested: change bytes only with a capture. Manual `text` check: focus a field first (touch down, ~150 ms, up, ~1 s gap).
