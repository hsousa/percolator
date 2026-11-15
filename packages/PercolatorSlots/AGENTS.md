# PercolatorSlots

Library `Slots` (machine-wide build/test slot queue: store, admission, sim registry, device lease, watchdog) + executable `xcslot`. No deps. Pure logic in `Slots/` (unit-tested: `RunPlan`, `Shims`, `Admission` (+ memory gate: pressure passed in, `MemoryGate`), `DevicePlan`, `Watchdog`, `OutputLog`, `SimEnsure`, `RunHistory`, `WeightSuggestion`, `Timeline*`); `Sources/xcslot` = I/O only.

## Invariants (every change)
- Store `$XCSLOT_HOME/v1` (else `~/Library/Application Support/xcslot/v1`) is shared with other worktrees, Debug/Release and non-Percolator callers: incompatible format change -> `v2/`, never rewrite v1 semantics. New ticket/claim fields optional, decode tolerant.
- Every queue mutation, sweep, priority write, admission decision under the pool `.lock` flock. All fds `O_CLOEXEC`. flock binds to the open file description (two `open`s in one process contend).
- Blocking calls (`FileLock.lock`, `enqueue`, `snapshot()`, `tryAdmit`, `setPriority`, `SimRegistry`, `DeviceStore`) run off the cooperative pool. `SlotStore.snapshot()` is read-only: never creates files, never sweeps or reaps, never includes devices. Only `xcslot status` calls `DeviceStore.snapshot()` (it takes free locks for an instant).
- I/O errors never delete a live ticket; the CLI fails open (any throw from `enqueue`/`tryAdmit` or lease I/O -> run unqueued/unleased). Compare tickets with `isSame`, not `==`.
- Exit codes (scripts parse them): child's status (signal n -> 128+n); 64 usage/lock-order refusal; 75 gave up; 124 watchdog kill; 127/126 not found/executable; 1 other failure. Shim `scripts/xcslot`: 69 = xcslot unavailable (non-run); `run` executes unqueued. `WaitMessage` holds exact stderr formats (tests and `scripts/test.sh` parse some).
- Run history (`history/runs.jsonl`) is written only after the slot is released and never changes a run's exit; new record fields optional, pruning keeps raw lines.
- Device lock files are never unlinked. A run holding a lease never `exec`s (spawn + supervise: exec closes the CLOEXEC lease fds). Unleased cases are deliberate (`docs/internals/xcslot.md` Device lease): don't "fix" piecemeal.
- QoS (#686): utility clamp only with `XCSLOT_QOS=utility` (opt-in: 1.4-2.5x slower, `docs/internals/xcslot.md` QoS data; don't make it the default without new data); prioritized runs keep the caller's. Never background QoS (E-cores only). Anything that wraps a whole benchmark/hold in a ticket passes `XCSLOT_QOS=default` (a clamp is inherited and can't be lifted).
- Timeline (#705, ADR 0013) `live/<pool>-<seq>-<pid>/`: only `xcslot` writes or prunes it (create via `.tmp-` dir + rename, prune when due, both under `live/.lock`, polled 2 s); readers (`TimelineReader`, daemon) never write. Writer holds the dir's `.lock` for the run (free + no `exit` event = holder died). Fail open: one note, never changes a run's exit; `finish` waits <= 2 s. New event kinds/fields additive (`Kind` is open, decode tolerant).
- Watchdog: hang report written BEFORE the kill; signal targets are pid + start time (never a recycled pid); a stalled stderr consumer never blocks the kill. `test-vm.sh` sets limits via env, never flags (older PATH `xcslot` rejects flags with 64).

## Read `docs/internals/xcslot.md` before changing
Store layout, liveness, sweep, admission order, memory gate, budgets, `HeldTicket.changes`; CLI wait/nesting/signals/child spawn/job control/PATH shims, `sim ensure` rules; device lease plan, order in `RunCommand`, slot/device inversion, `XCSLOT_DEVICES`; watchdog limits, `test.sh` per-lane caps, kill, hang report, last output, overdue reaping, idle activity; run history record/append/prune, `RunMeter`, weight suggestion (`--weight auto`); child QoS clamp + its benchmark; timeline files, events, capture, samples, retention.

## Tests
- `CLITests` (`.serialized`): `XcslotBinary` finds the built binary next to the `.xctest` via `dladdr`. Terminal tests run under `script -q /dev/null`, status via file. `CLISandbox` uses `realpath` (not `resolvingSymlinksInPath`: `/private/var` -> `/var`), own `XCSLOT_HOME`/`XCSLOT_BUDGET`, blockers released by `go-<name>`/`go-all` files.
- `WatchdogCLITests`: sandbox per test, short intervals, fake `XCSLOT_SAMPLE`, perl children set `$SIG{TERM}` first. Ctrl-Z `suspend`/`resume` hooks untested (`script` hangs on a stopped job).
- Never real `simctl`: `SimEnsureTests` over fixture `simctl list -j`; `SimEnsureCLITests` = one fake `XCSLOT_XCRUN` script per test process, behaviour from `FAKE_SIM_DIR` files.
- `DeviceLeaseCLITests`: fake `xcodebuild` = symlink to `/bin/sh` run as `xcodebuild -c '<script>' test -destination id=X`. In-process lock tests: "released" is `eventually` (a child forked by a parallel CLI test holds our fds until its exec).
