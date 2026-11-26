# Simulators (daemon side) internals

How `PercolatorCore/Simulators/` works: simctl, controls, worker supervision, attach/holds/warm grace, frames, agent ops, video lane, state push, screenshot/app. Read on demand; rules for every change: `packages/PercolatorCore/Sources/PercolatorCore/Simulators/AGENTS.md`. Update in the same change that alters the behavior.

## simctl (`ProcessSimctlRunner`)

Runs on `ProcessRunner.capture` (#463; no thread held for the run, `Git/AGENTS.md`): 30 s deadline and cancellation kill the process group (SIGTERM, SIGKILL after `ProcessRunner.killGrace`); an already-cancelled caller never spawns; stdout cap 16 MiB (`outputTooLarge`, never truncated); stderr 4096 B; spawn failure → `xcrunMissing`, pipe read error → `failed`; errors → `simulatorUnavailable`. `boot`/`shutdown` treat "current state: Booted/Shutdown" as success. `SimulatorProvider` lists iOS runtimes only; records `deviceTypeIdentifier` per udid.

## Controls (`SimulatorControlService`)

simctl: appearance, contentSize (ASCII letters/`-`), increaseContrast, locationSet (`%.6f,%.6f` rebuilt from parsed doubles, |lat|≤90 |lon|≤180), locationClear. Worker `axSet {key,value}`: reduceMotion, reduceTransparency, buttonShapes, voiceOver, colorFilter, liquidGlass. No worker → `simulatorUnavailable`.

## Worker supervision (`SimWorkerClient`)

- Timeouts (`SimWorkerTimeouts`): `hello` 90, `axSet/axGet/axStatus` 180, `uiTree` 30, `text` 45, `fold` 60, else 30 s; must exceed the kit's worst cases (`budgetsCoverTheWorkersOwnWorstCase`). `frame` timeoutMs clamped to 25000. Timeout keeps the child (worker is serial: queued requests can time out).
- Wedge: 3 (`wedgeLimit`) consecutive wedge signals per op (timeout with no earlier request pending, or ok:false "framebuffer busy"/"hid timed out") terminate the child → crash path. Never cancel a `send` to bound a slow worker op (cancelled send drops its pending entry while the worker is still busy → next request looks wedged); `AX` reads are budgeted by waiting, not cancelling.
- Crash: in-flight fail "crashed"; first crash (or failed spawn) → `restarting`, lazy relaunch by `send` after 1 s; second within 60 s → `fused` (`workerFuse`) until `recover()`. `stop()` is final and idempotent (no relaunch, even for a sleeping send); fused stays fused.
- `hello` capabilities cached per launch (cleared on stop/crash/`invalidateCapabilities`); `helloReasons` = `reason.<cap>` keys. `SimWorkerClient` implements `invalidateCapabilities`/`helloReasons` as `async` (sync overload loses to the extension default).

## Attach, holds, warm grace (`SimulatorService`)

- Wire attach starts the ring (`ringStart`, idempotent on the worker) only when `startsRing` (false for tool connections: no ring name, ring fields 0). Ring failure is not an attach failure. Ring replies ordered by `ringRequests` sent/applied counters, NOT epoch (a relaunched worker restarts at 1): an older reply returns the recorded ring and never unlinks the recorded name. New name ≠ recorded → old name `shm_unlink`ed. Ring name only for `wantsRing` (local, non-tool).
- Holds: one per (connection, session) (`HoldKey`). A new hold clears its input seq; a re-attach keeps counting. A failed first attach drops its hold (and tears down an orphan worker). `release` of the connection's last hold on the udid ends its lane subscription/stream; last hold on the udid → warm. A detach overtaking its attach is a no-op (clients serialise per device). `connectionEnded` drops all holds + seq keys.
- Warm grace (45 s, `graceClock`; `.zero` = immediate teardown, tests asserting immediate stop pass it): worker/token/caps/folds/settings kept; hidden from `worker(for:)`, `deviceStates`, `input`; ring forgotten; `settle`: `onDetach` (lanes stop first or the watchdog's remap re-`ringStart`s), `ringStop`, `shm_unlink`; timer → `teardown`. Wake (any attach) awaits `waking[udid]` so `ringStop` precedes every new `ringStart`. `SimulatorWarmGraceTests`.
- Ring: `shm_unlink` after `ringStop` (2 s budget on `ringStopClock`) + `stop()`; a crashed worker's name is unlinked only at the next attach/detach/shutdown; no startup sweep. Stale ring seen by a lane → `refreshRingIfStale`. Concurrent attaches of a udid join one task.
- `rotate`: device rotation `orientations[udid]` vs foldable picture turn `folds.pictureDegrees`: the picture turn is NEVER `orientations` (that is what `reapplyOrientation` replays after hello, before `registry.insert`, and after fused `recover`; replaying the picture turn rotated a real device). Pushed `orientationDegrees` = picture ?? orientations ?? 0 (ring header/lane config always 0).
- `fold`: angle finite 0...180 else `invalidRequest`; hello must list `fold`; sends `%.3f` angle with `-0` normalised (worker refuses a sign), `ms: 600`; ok → `folds[udid]`; ok:false → `foldSeed` re-read then error. `pose` events apply to `folds` only while token current; never touch `orientations`. Events flow only while a frame pump runs (tool-only/warm attach emits none); latency up to ~4 s.
- `input`: ≤64 events (`maxEventsPerBatch`), x,y in 0...1, pointer 0 only. `seq` per (connection, session, udid) (`InputKey`): `seq <= last` silently ignored; consumed once the batch validates. Per-udid task chain (shared across connections) so batches never interleave. After a failure only `up` events still sent; first error thrown. Coordinates `%.6f`.
- Read-back: never throws, failure = nil field; no simctl getter for location (`locations[udid]` = last set). One `axStatus` outstanding per udid, waited ≤10 s, never cancelled by the budget. `pendingAX` overlays a set value until a read agrees or 10 s (helper reads stale pref right after a set). `deviceStates()` never says hello (a push must not wait 90 s). A hello before boot lacks `fold`/`framebuffer`: `boot` and list transitions re-derive capabilities in the background.

## Idle shutdown (#1018, `SimulatorIdleShutdown`, `SimulatorService+Idle.swift`)

- Check order: setting (read per check; 0 clears idle starts and reads nothing) → registry entries with a `name` (none = no `simctl`) → one `simctl list devices -j` across every platform (`list` shows iOS only) → per booted candidate: lease (`DeviceStore.isHeld`), tabs, holds.
- Idle start per udid (compared uppercased) = the first check that finds it unused. Reset by a check that sees a lease, hold, attach or tab, or sees it not booted or no longer registered; use between two checks goes unseen. Time spent off doesn't count; a changed limit applies to the idle time already seen. Time = clock elapsed (Mac sleep included).
- A failed list read changes nothing (idle starts kept), logged once per distinct message. `SimRegistry` reads an unreadable or corrupt file as empty: that check shuts nothing down and idle starts over. A failed shutdown is logged and waits another full period.
- Residual race: a lease taken between the probe and `simctl shutdown` loses the device to the shutdown (`xcodebuild` boots its destination again).

## Device frames (#351, `DeviceChrome/`, `SimulatorService+Frames.swift`)

- Foldable `.cover`=displays[0], `.inner`=displays[1]; all-or-nothing (any bad input → `[]`); trusted only when hello has `fold` AND `framebuffer`. Chrome composite PDF is nine-sliced (black interior fits ONE screen size); canvas ≤2048 pt; PDFs size-capped before opening.

## Agent ops (#291, `SimulatorAgentOps.swift`)

- `uiTree`/`text`: hold check; hello must list `accessibility`/`keyboard` else `simulatorUnavailable` (+ `helloReasons`). `uiTree` reply: elements x/y/w/h finite in 0...1, w/h > 0, ≤2000 elements, else the whole reply refused (never clamped).
- `text` limits (validated before the hold check; same as kit `text` op, pinned by `theWorkerAcceptsTheDaemonsTextArguments`): ≤1000 Characters, ≤100 keys from `textKeys`.

## Video lane (#289, `VideoEncodeLane`, `SimulatorLanes`, `FrameEncoding`, `LaneSupport`)

- Stream ids: allocated by `RequestHandler` only after attach succeeds, one per (connection, udid) from `VideoStreamIDs` (one counter shared with browser media, 1...0x3FFF_FFFF); sessions of one connection share the stream and lane subscription (`Stream.sessions`). Routing ignores (never drops the connection for) garbage, foreign ids, unsubscribed remotes; tool-scoped connections never reach it. `unsub session:<id>` → `sessionUnsubscribed`.
- `VideoEncodeLane` (`window` 2, `stallTimeout` 5 s, `maxEncoders` 4, `startInterval` 1 s): groups per `(codecPrefs, maxLongSide)` share one encoder; start rate-limited per connection (newest held start replaces older; timers on `startClock`); same connection again = supersede (new epoch, seq 0). Pump encodes only for ready subscribers (no send in flight, `unacked < window`) when the counter moved or a keyframe/config is due; others get `needsKeyframe`. Orientation change bumps config version without reconfigure. Payload > `SimulatorWire.maxFramePayload` dropped + keyframe forced. `ack` ignored for foreign epoch/unknown seq; keyframe requests coalesced per 250 ms. Stalled send → `stop(.stalled)` for that subscriber only (cancelling the connection would kill terminals). `detach` cancels AND awaits the pump before stopping encoders; other releases may `stop` mid-`encode`.
- Watchdog (separate task per lane, never blocks `detach`): per `watchdogInterval` 3 s while booted (`isBooted` false → reset): counter unchanged → stage 1 config+keyframe resend, 2 fresh encoders (skipped if worker not running), 3 `ring.remap()` once, ≥4 nothing until the counter moves. Heartbeats count as progress. `isBooted`: list cached `bootStateMaxAge` 1 s, joins an in-flight list, failure → true.

## State push (`SimulatorStateHub`, `Server/DaemonServer+Simulator.swift`)

- `simulator.subscribe`/`unsubscribe` never reach `RequestHandler` (read loop handles them before the `simulator.` prefix arm); remote needs `sub session:<id>`; second subscribe per session replaces the first.

- `screenshot`: `--display=primary` required (Duo fails "Cannot choose between 2 displays" without it); `primary-1` only while the foldable's worker last reported `screen: inner`. Returned PNG re-encoded above `AttachmentLimits.maxReadBytes` 8 MiB (base64 must fit the 16 MiB frame); attachment keeps full bytes.
- Full capture (#312): a downscaled capture is moved into `ScreenshotCache` (actor; `$TMPDIR/percolator-sim-full-<uuid>` 0700, files 0600; newest 4 entries / 256 MiB, oldest evicted, a lone oversize entry kept; `shutdownAll` → `removeAll`, which also closes it: later `adopt` throws, `read` → `notFound`) and returned as `SimulatorScreenshot.full{id,size,path}`; adopt failure = no `full`. `maxCaptureBytes` = `SimulatorFullCapture.maxSize`. Init sweeps sibling `percolator-sim-full-*` dirs with mtime > 24 h, once per process off-thread (Debug/Release daemons share `$TMPDIR`: another daemon's idle cache can be swept; its reads answer `notFound`). Tool captures (`keepsFullCapture: false`) are never cached. `simulator.screenshot.read`: session AND udid must match the entry else `notFound`; `length` in 1...`maxChunkBytes`, `offset` 0...total, bounds checked.
- `app`: bundle id `[A-Za-z0-9.-]{1,255}` not starting `-`; URL <=2048 B, not starting `-`, no whitespace/control; device must be booted.
