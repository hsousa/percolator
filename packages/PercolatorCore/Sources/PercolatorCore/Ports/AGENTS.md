# Ports (#257)

Session dev server discovery; wire models in `PercolatorProtocol/Ports.swift`. Read `docs/internals/ports.md` before changing attribution, polling, or the subscribe stream.

- Attribution (`PortAttribution.attribute`, matching via `SessionRootOwners`, shared with approval origins #500): ppid walk > pgid > sid against `SessionRoot.pid`; none matching = dropped. Daemonized (`setsid`/double-fork), tmux, docker, launchctl missed by design.
- `roots` closure MUST cover every session that has processes (not only subscribed ones). Exited processes excluded (pid reuse). `Daemon.makePorts`: terminal roots first, then agents.
- `PortDiscovery`: poll only while a subscriber exists; clock injected; lsof error/timeout keeps last lists; push only on change; stop bumps a generation so in-flight scans are discarded.
- `ports.subscribe`: `.accepted`, then always a snapshot (even empty), then changes; one stream per (connection, session), second replaces first; every exit path calls `unsubscribe(id)`. Unknown session = empty snapshot.
- Tests: no real lsof (`FakeLsof`, `ManualClock`).
