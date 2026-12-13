# 0049. The daemon mirrors every terminal in libghostty-vt; clients get a VT snapshot and keep SwiftTerm

- Status: Accepted
- Issue: #335 (epic #25)

## Context

- The daemon keeps each terminal's output as raw bytes: a 2 MiB `ByteRing`, persisted by `ScrollbackStore`. A client attaching (new tab, iOS, reconnect, overflow) re-parses up to 2 MiB. A program that redraws constantly (Claude Code) leaves only a few screens of history in the ring. A ring that has rolled past where a program entered the alternate screen or set its modes replays a wrong screen. Queries in a replay go unanswered by design, and a query made while no client is attached gets no answer.
- libghostty-vt (MIT) is the engine half of Ghostty: parser, screen and scrollback state, a render-state iterator, key/mouse/paste encoders, selection, a VT formatter. It has its own release line (`vt-1.0.0` 2026-11-06, `vt-1.1.0` 2026-12-10) and a C ABI that is stable across 1.x: minors only add functions, types, enum values or trailing fields of sized structs. Its binary snapshot format is excluded from that promise.
- It draws nothing. Ghostty's renderer lives in the full libghostty, which only drives a child process it spawns itself and has no iOS build. A client on libghostty-vt writes its own renderer, input, IME, selection, links and accessibility for each platform. Another app that did this wrote about 5,000 lines; our SwiftTerm layer is about 500.
- Spike (#335, `vt-1.1.0`, zig 0.17.1): an xcframework with macOS, iOS and iOS-simulator slices built in about 2 minutes. On the #336 fixture streams plus extra cases (17 in all), its screen state matched SwiftTerm 1.99 in every case: Ink redraws, alternate screen, DECCKM, Kitty keyboard, reflow, wide/emoji/ZWJ graphemes with mode 2027, mouse modes, OSC 8, Kitty graphics. It parsed 1.2-2x faster than SwiftTerm. A 10k-line scrollback took 17 MB resident and 0.8 MB after `ghostty_terminal_compress` (2 ms).

## Decision

The daemon runs one headless libghostty-vt terminal per PTY, fed every output byte, sized with the PTY. That mirror is the only party that answers terminal queries (DA, DSR/CPR, DECRQM, XTVERSION, OSC 10/11, colour-scheme reports), whether or not a client is attached. Clients stop answering queries. A client attaching gets a VT snapshot of the mirror: plain VT sequences from libghostty's formatter that recreate scrollback, screen, cursor, modes and colours, never the library's binary snapshot. Live bytes follow. Clients keep SwiftTerm behind `TerminalRenderer` and parse only that snapshot. The mirror compresses idle scrollback and holds a line-based history instead of a 2 MiB byte window.

libghostty-vt enters `PercolatorCore` only, as a SwiftPM `binaryTarget(url:checksum:)`: a macOS xcframework that our own script builds from a pinned upstream `vt-x.y.z` tag and publishes as a GitHub release asset. Only whoever bumps the pin needs zig. This is the third exception to "third-party only in PercolatorUI" (GRDB is the second, ADR 0026). The apps never link it under this ADR.

Rejected:
- Replacing the client renderer now (Mac + iOS on libghostty-vt): about 5k lines for no visible gain over SwiftTerm, which already parses off main and draws on both platforms. It stays possible later behind `TerminalRenderer` and the conformance fixtures.
- Keeping the byte ring: the replay faults above are inherent to a byte window.
- A SwiftTerm `Terminal` as the daemon mirror: it has no compressed scrollback, no formatter for a VT snapshot, and drags an app-facing UI library into the daemon.
- Committing the xcframework: 27 MB per macOS build in git history.
- Building it with zig on every checkout: it makes zig a dependency for every contributor and CI run.

## Consequences

- Attach, reconnect and iOS repaint from one snapshot of the current state, with a long, compressed history. The replay-muting machinery (`ReplayFlag`, the parked-delta rules in `docs/internals/terminal-output.md`) goes away once no client answers queries.
- Wire change (`ProtocolVersion` bump): the attach result carries a VT snapshot instead of the ring's bytes. Old clients inside the `ProtocolWindow` still answer queries themselves, so the mirror answers only when every client attached to that terminal has stopped answering (none attached counts).
- OSC 10/11 and colour-scheme answers depend on a viewer's appearance, which can differ between clients. The daemon answers with the appearance last reported for the session (a wire addition).
- A full-history snapshot can be bigger than today's 2 MiB replay. The history sent on attach is capped (depth decided in the snapshot sub-issue); the mirror keeps more.
- The persisted scrollback stays VT bytes. A restored terminal rebuilds its mirror from the persisted VT snapshot. libghostty's binary snapshot never reaches disk or the wire, so a library bump never needs a data migration.
- Bumping libghostty-vt within 1.x means a rebuild, a new release asset and a checksum change, plus a run of the conformance fixtures against the mirror. A 2.x needs a new ADR.
- Licence notices: libghostty-vt (MIT), plus the simdutf, Highway, Wuffs and zlib code it statically links (#313).
- `LayeringGuardTests` and root AGENTS.md Layout gain the binary target when it lands. A later client renderer on libghostty-vt needs its own ADR. It inherits the same pinned artefact (iOS slices included) and the "VT snapshot only" rule, so no wire change is needed.
