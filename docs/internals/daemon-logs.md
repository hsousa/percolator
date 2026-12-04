# Daemon logs (#1257)

What the daemon keeps in the unified log, so a client's stale mirror can be traced after the fact. Subsystem `dev.percolator.daemon`. macOS persists `notice` and above only: `info`/`debug` lines are gone once the live stream ends (#757), so anything needed after the fact logs at notice.

## Categories for a client's view of the host

- `links` (`LinkTrace`, `EventHub`): one line per link event, prefixed `link <8 hex of the connection id> [<peer> <clientKind> v<protocol>]`. Peer = `local pid N` (local socket) or `device <id> "<name>"` once a remote link passed the gate; unpaired remote links (pairing, refused handshakes) are not traced.
  - `accepted` (local) / `admitted` (remote), `hello (accepts N+)`, then the hello's answer: `welcome seq S epoch E: P projects, N sessions; slash commands <projectID> <provider> <count> ...` (`none` = no list), or `hello refused: <code>`.
  - `closed: <reason>`: `peer closed`, `dropped: event overflow (slow consumer)`, `dropped: an event send failed (peer gone or stuck)`, `protocol error <code>`, `transport error: <Type>.<case>` (or `<domain> <code>`; never the message), `closed by the daemon (a stream send failed)`, `no hello in time`, `daemon stopping`, `device revoked`, `remote access turned off`, `remote addresses changed`, `background link limit reached`, `tool token revoked`. The first reason recorded wins: whoever closes a link records why before cancelling it; `run`'s streams get the connection as a `TracedTransport`, whose `cancel()` records `closed by the daemon` unless a reason already is.
  - The trace starts at accept (local) or admission (remote): handshakes, pairings and refusals before admission log nothing here (`remote`, `devices`).
  - `<link>: event subscription overflowed with N events pending`: the hub cut the link's subscription (`EventHub.defaultCapacity`); its close line follows once the forwarder notices.
- `projects` (`ProjectUpsertLog`): every `project.upserted`: `project.upserted <projectID>: added`, or the changed fields by name (`settings`, `worktreePool`, ...); `slashCommands` as per-provider counts (`slashCommands[claude] 120 -> 123`, `(names changed)` at the same count).
- Related: `remote` (listener), `devices`, `person` (unverified local clients), `project-commands-probe`, `catalog-probe`.

Never logged: tokens, person tickets, invitation secrets, prompts, transcript text, project names or paths (ids only).

## Reading them

Release daemon (`percolatord` inside the app); add `--last 2h` or `--start '2026-12-04 00:40'`:

```bash
log show --info --style compact --predicate 'subsystem == "dev.percolator.daemon" AND category IN {"links", "projects", "remote", "devices"}'
```

Debug daemon (`swift run percolatord`, `~/.percolator-dev`): same subsystem; tell them apart by `process`/PID (`AND processID == <pid>`). Live: `log stream --level info --predicate '…'`.

A stale mirror reads as: the device's last `welcome` line (its commands counts), then `project.upserted` lines after it with no `closed` line for that link (events should have reached it), or a `closed` with overflow/send failure and no later `admitted` (it never resynced).
