# Incremental transcript (#628)

## Agent surface split (#638)

- `AgentSurfaceView`'s body never reads `session.conversation`: a publish would re-run it and with it `Composer` and `StatusBar` (closure fields never compare equal). It reads `AgentSurfaceFacts` only (Client's narrow observed values: `phase`, `hasItems`, `pendingRequests`; `docs/internals/agent-session.md`). A new surface need that a streamed chunk doesn't change = a new narrow value there + a field on the facts.
- Conversation readers = child views: `AgentTranscriptSection` (rows, Retry, `taskKeysByToolUse`), `AgentTodoSection` (`IncrementalTodos`: rescans only when a change touches a main-agent TodoWrite/TaskCreate/TaskUpdate item, a known TaskCreate's result, or is unknown; chip from `session.tasks`).
- Pinned by `AgentSurfaceObservationTests` (incl. a source check of the body), `IncrementalTodosTests`. Trace: `view.body` events (`agent.surface`, `composer`, `statusbar`) while a reply streams = 0 (`docs/internals/perf.md`).

## Rows

- Hosts keep one `IncrementalTranscript` per surface (`@State`: `AgentTranscriptSection` (the agent surface's transcript, #638), `TaskDetailView` reads `subagentRows` from its own), never `TranscriptBuilder.rows` per publish (reference only: tests, non-session hosts).
- `IncrementalTranscript` (PercolatorUI) keeps `TranscriptBuilder.rows` up to date from `AgentSession.conversationChanges(since:)` (Client `ConversationJournal`). Equality with the full build is pinned by `IncrementalTranscriptTests` (scripted + 40 random seeds).
- A new row rule goes in `TranscriptBuilder` (`build`/`tail`/`limitTurn`/`streamingOffset`); `tail` (activity row #579, queue, exit) is rebuilt every update from the body's last turn, never cached; anything new a row reads from the conversation needs `ConversationJournal.note` to name its item or tool, else the row goes stale.
- Denials (#812): a notice with `toolUseID` naming a call in the conversation draws on that call's row (`Context.denials`, newest wins), no row of its own. Incremental keeps `denials` at registration; a notice naming a call not seen yet waits (`waitingDenials`) as a notice row, and the call's arrival dirties it and the call's owner (`registerDirty`). The journal names the tool.
- Falls back to a full build on: unknown changes (gap > 64 revisions, snapshot, clear, prepend), another session, a duplicate tool id, a nested item before its tool call (then `TranscriptBuilder` output until a reset).
- A rebuilt entry replaces its rows one for one only when the count and every id match; otherwise it and all later entries are laid out again from its start (`stablePrefix`). Fork marks are re-marked per turn (prompt-delimited) via sorted position lists, never by a full scan.
- Output = `TranscriptRows` (64-row chunks; a write copies one chunk; a public subscript write drops the hint) + `changes` (`previous` generation, `stablePrefix`, `changed`). The table (`TranscriptItemDiff.following`, `TranscriptItemStore.apply`) uses it only when `changes.previous` is the generation it applied last and Load earlier didn't toggle; a row whose id changed in place, a tail that reorders or repeats an id, or no stable prefix falls back to `between`.
- Cost per streamed chunk pinned by `aStreamedChunk…` tests (200 vs 2,000 rows); timings `TranscriptStreamingBenchmark` (PERCOLATOR_BENCHMARK=1): 233 rows 1.17 -> 0.095 ms, 2,333 rows 9.53 -> 0.154 ms per publish.
