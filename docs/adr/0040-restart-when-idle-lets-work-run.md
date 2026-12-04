# 0040. Restart when idle lets work run unless asked to hold

- Status: Accepted
- Issue: #1248

## Context

ADR 0006 made a draining daemon hold every new prompt in the persisted queue until it restarts, so the restart converges. The window protocol (ADR 0036) then made the Mac app ask every older in-window daemon to restart when idle at connect: each app update froze new turns until every agent went idle, and the Mac showed the wait as a full-width banner. People wanted to keep working through a pending restart (accepting that it comes later), or stop busy sessions themselves to bring it forward.

## Decision

A drain carries a hold flag (`DaemonShutdownParams.holdNewWork`, `DaemonDrain.holdsNewWork`, wire 172; missing = hold, the 0006 behaviour). A non-holding drain lets prompts, queues, child events and housekeeping run as usual, and stops the first time nothing blocks. It holds new work, reads the blockers again, and releases the hold if something started in between, otherwise stops. Sending `daemon.shutdown{whenIdle}` again retargets a running drain's action and hold. The app's automatic restart of an older in-window daemon asks for a non-holding drain, and only of a daemon at 172 or later; an older one is never asked automatically (its drain would hold everything), and the app offers the restart instead. The out-of-window mismatch drain over Hello keeps holding: that client can't work with the daemon at all. The Mac shows a pending restart as a toolbar pill with the busy sessions, a hold toggle, Restart Now and Cancel; paired devices show a read-only notice while a drain holds.

Rejected: always holding with a better UI (the person still can't work); never holding (a busy day pushes the restart back indefinitely with no way to converge but Restart Now); a timeout that forces the restart (kills work the person didn't choose to lose).

## Consequences

- Supersedes 0006's "a draining daemon holds new prompts": only a holding drain does. Every turn start path still checks `SessionManager.draining`, which now means "holding".
- A non-holding drain may wait forever under steady work; the person converges it with the toggle or Restart Now.
- Both new fields are frozen like the rest of 0006's drain surface: never renamed, retyped or made required, decoded leniently.
