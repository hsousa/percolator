# 0006. Restart when idle: drain requests travel on Hello

- Status: Accepted; holding new prompts while draining superseded by 0040
- Issue: #494

## Context

Replacing the local daemon (protocol mismatch, Restart/Quit Daemon) stops every provider process: a turn in flight, a pending approval and background tasks (children of the provider's process group) are lost. Under a protocol mismatch the app cannot send the old daemon any request: peers must match `ProtocolVersion` exactly and the daemon answers every hello of another version with `versionMismatch` (`VersionGate`). `Hello` and `VersionMismatch` are the only messages every daemon and client version decode; both are synthesized or lenient Codable that ignore unknown keys. Today a mismatched daemon is replaced (launchd kickstart) silently only when it reports 0 running terminals and 0 busy agents, else the banner asks to kill.

## Decision

A client asks a daemon to restart once idle with an optional `Hello` field. The daemon honours it only on the local socket, non-tool hellos, and only on the mismatch path (a matching client uses a normal request). It starts draining and answers `versionMismatch` whose `VersionMismatch` carries the drain state and its blockers; the client retries its hello to follow progress and replaces nothing until the daemon restarts itself. Daemons that predate the field ignore it and report no drain state: the client keeps today's behaviour for them. Idle = no provider turn actively running (a turn waiting on the person counts as idle) and no running background task; terminals and hand-off TUIs never block. When idle the daemon runs its normal bounded shutdown with the launchd self-restart. Turns cut short by any restart are continued by the next daemon once (`lastExit.reason == .daemonRestart`).

Rejected: a Unix signal (`launchctl kill SIGUSR1`: kills daemons without a handler, no progress channel); a pre-hello request set (a second version-stable surface to freeze); drain only from same-version clients (misses the protocol-bump case, the common one); per-agent holder processes keeping providers alive (#495: frozen holder protocol, unsupervised agents, orphan reaping, a new socket to secure).

## Consequences

- `Hello`'s drain field and `VersionMismatch`'s drain fields are frozen like the rest of both types: never renamed, retyped or made required; decoding stays lenient (a wrong-typed value reads as absent).
- The mismatch answer may now change daemon state. Only a local, non-tool hello may trigger it (fails closed: remote and tool hellos get versions only, as today).
- A draining daemon holds new prompts in the persisted queue and dispatches them after the restart; every turn start path checks the drain.
- A drain never ends by timeout: a blocker that never finishes (dev server) needs the person's Restart now or Cancel (same-version clients only).
