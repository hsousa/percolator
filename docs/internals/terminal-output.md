# Terminal output, daemon stream to screen (#642)

Path: `DaemonClient` stream (`TerminalEventBuffer`) -> `TerminalSession` loop (main) -> each sink -> `SwiftTermRenderer`'s `TerminalFeedQueue` worker -> SwiftTerm parse (off main, under the terminal lock).

Why: an event-count `AsyncStream` buffer (256) overflowed whenever main stalled; the client ended the stream, the session reattached, and the 2 MiB replay parsed on main stalled it again (feedback loop).

## Client buffer (`PercolatorClient/TerminalEventBuffer.swift`)

- `subscribe(terminal:byteCapacity:)`, default `DaemonClient.defaultTerminalByteCapacity` 8 MiB of unread output.
- Unread output merges into one `.output` event; notices (`.ended`) queue between outputs, never merged, cost no bytes.
- Output that would pass `byteCapacity` is refused: `DaemonClient` ends the stream, DROPS the queued backlog (`finish(discardingQueued:)`: the replay repaints, parsing it would be wasted) and unsubscribes (`streamEnded` reattach in `TerminalSession`, fresh replay). Past 8 MiB a replay (<= 2 MiB) is cheaper than catching up.
- Held output (before the subscribe answer) is released with `bounded: false`: its own caps (`defaultHeld*Capacity`) bound it, never `byteCapacity` (else a small capacity ends a fresh stream before it delivers, and the session loops on backoff).
- One reader: a parked reader is resumed directly by `push`; a second concurrent reader ends the first (nil). A cancelled reader abandons the buffer (finished, queue dropped): the next output is refused, so the client ends the stream and unsubscribes. A reader that just stops iterating has no hook: its stream fills to `byteCapacity`, then ends the same way. `finish` delivers what is queued, then nil; pushes after it are refused. Notices are refused only once finished.
- Never go back to an event-count buffer.

## Session (`TerminalSession`)

- One `.output` event = everything since the last read; replay/live split by `replayLeft` as before.
- After each output event the loop awaits `waitForRoom()` on every bound sink (default: returns at once). A renderer behind on parsing holds the loop, so the backlog waits merged and bounded in the client buffer, not in renderer memory.

## Warm re-show (#635)

- `TerminalRendererHost.dismantleNSView` (`SwiftTermHost` = the SwiftTerm one) calls `TerminalSession.park(view)`, never `unbind`: the last renderer of a running session is kept (strong, `parked`) with its screen; `makeNSView` takes it back via `unpark()` (`TerminalRendererHost.renderer(for:)`). Renderer callbacks hold the session weakly (no cycle); each host shows the renderer inside its own container NSView (SwiftUI tears an old host down after the new one is made: its teardown must not reach the moved renderer); dismantle parks only a renderer still in its container and clears the window-bound callbacks. `stop()` drops the parked view and the buffer. Cap pinned to Core's scrollback (`TerminalParkedDeltaLimitTests`).
- While parked, `pending` collects what the view missed (`deltaOwner`, weak: a freed view's address must never match). Its rebind feeds that delta (as replay: queries in it go unanswered) with no reset and no attach, then re-sends `lastSize`; also in `.connecting`/`.reconnecting`/`.unavailable`. Any repaint meanwhile (overflow, reconnect, restart) makes `pending` a complete replay: the rebind resets and paints from it. Past `maxParkedDeltaBytes` (2 MiB = daemon scrollback: the replay then parses less) the delta is dropped and the rebind reattaches.
- A different renderer binding drops the parked one (reattach as before). Parking with another renderer still bound = `unbind`.

## Renderer (`PercolatorUI/Terminal/TerminalFeedQueue.swift`, `SwiftTermRenderer`)

- `feed`/`feedReplay`/`reset` enqueue on one serial `DispatchQueue` worker per renderer (`.userInteractive`). Order kept; bytes queued behind the running batch merge with the previous op of the same kind (replay or live; a reset separates).
- SwiftTerm's `feed(byteArray:)`/`feedSender` are documented safe off main (render owner + terminal lock). Never call SwiftTerm's `feed`/`resetToInitialState` directly: it would run out of order with the queue. Reset = RIS (`ESC c`) through `feedSender`.
- Who answers queries (#1386, ADR 0049): a 198+ daemon's attach is a snapshot of its mirror (`TerminalSubscription.isSnapshot`), painted as the replay (reset, then `feedReplay`), and the daemon answers every query. `TerminalSession` sets `setDaemonAnswersQueries` on every renderer before that repaint and on each bind; the renderer then drops every answer made on the feed worker (live or replay) and pushes no 997 on a theme change (the daemon does, on `terminal.theme`). Main keeps sending mouse, focus and key input. While an older client is attached the daemon stays silent and only that client answers: an older client that stops parsing (a backgrounded iPhone with its socket open) leaves queries unanswered until it detaches; this lasts only while clients below 198 are in use.
- Older daemons only (until the window's floor passes 198): the replay flag (`ReplayFlag`) is set on the worker around a replay batch; the parse is synchronous there, so `send(source:)` drops every query answer it produces, and the renderer answers live queries. Only off-main sends are dropped: main keeps making mouse/focus reports during a replay parse and they must go. The parked-delta and reset rules below that mention muted queries matter only on this path.
- A reset does NOT drop queued, unparsed bytes before it: live bytes may hold queries whose program waits for the answer (the replay after the reset is muted). Cost bounded by `room` + one event.
- `room` 1 MiB of unparsed bytes: past it `waitForRoom` suspends (cancellable). `drained()` = everything enqueued parsed (tests read the screen after it).

## Signposts (`docs/internals/perf.md`)

`terminal.deliver` (main, per output event), `terminal.parse` (worker, per batch), `terminal.reattach` (event, cause). Acceptance numbers for #642: main time in `terminal.deliver` and reattach count by cause under `scripts/perf.sh --load` (person-run).
