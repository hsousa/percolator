# Link liveness (#842)

## Transport (Protocol)
- No wire change: WebSocket control-frame ping/pong under the Noise layer (`SecureTransport.checkAlive()` forwards to its base).
- `WebSocketTransport` starts a watchdog when the connection first turns ready (dialled and accepted alike). Every `LinkLiveness.interval` (15 s, injected `clock`) it ticks: `LinkLiveness.tick` says `.ping` (send a ping with a pong handler) or `.dead` (end with `WebSocketTransportError.silent`).
- `noteHeard()` = anything at all from the peer: a pong, an inbound ping, any message, any chunk of a long message. Dead = no `heard` for `silentTickLimit` 2 ticks (30-45 s of silence).
- The reader held up by us (`state.paused`, the pre-handshake pause) never counts: the tick treats it as heard.
- Tolerated silence (#1196): `FrameTransport.tolerateSilence(true)` (`LinkLiveness.toleratesSilence`; `SecureTransport` forwards it) excuses every tick like a held-up reader; turned off, the next interval starts fresh (dead after 2 more silent ticks). The daemon sets it on a phone's connection while it reports `background` (suspended apps can't pong); its 10 min `backgroundLinkLimit` bounds it.
- `checkAlive()`: false when not ready; else pings and races "anything heard after the count taken before the ping" against `probeDeadline` (5 s). Timeout ends the transport `.silent`; a cancelled caller gets true (nothing learned). Ending the transport resumes every waiting probe with false.
- `LinkLiveness` is a pure tick state machine so Protocol tests need no clock; transport tests use `ManualClock` (one more copy, `ManualClockSyncTests`).

## Client
- `DaemonClient.checkAlive()` (nonisolated) -> `DaemonLink.checkAlive()` -> `DaemonStore.checkLink()`: a false answer with the same `linkGeneration` sets `skipNextBackoff` and closes the link; the run loop sees its events end and redials without sleeping. The flag is spent once and cleared by `adopt` and `stop()`.
- Person intents (#989): `AgentSession.perform` (via the registry's `checkLink`) and `DaemonStore.sendChecked` start `checkLink()` beside the request, never cancelled with it (one check runs at a time: it may guard another request); a dead link fails the request (`connectionClosed`, or the transport's own error, e.g. `.silent`) within `probeDeadline` instead of the 30-45 s watchdog. `AgentSession` reads any non-protocol, non-client error as a lost connection.
- The loop's backoff sleep runs in `backoffNap`; `reconnectNow()` cancels it (the loop tells a woken nap from its own cancellation by `Task.isCancelled`).
- `HostsLifecycle(hosts:paths:wakes:)`: unsatisfied -> satisfied reconnects the unconnected and checks the connected; an interface appearing checks connected links; an interface lost reconnects all (unchanged); a wake checks connected links and `reconnectNow()`s the rest. Mac: `AppModel.start` builds it with `NSWorkspace.didWakeNotification` (not under UI tests); iOS passes no wakes; with `reportsPresence` (iOS, #1196) the background keeps connected links (a kept link lost there is parked: stopped, never redialled while suspended) and parks the rest; the foreground checks every kept link and starts the parked hosts.
