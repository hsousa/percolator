# AgentSession publishing (#628, #637)

- `conversationRevision` +1 per `publish()`; `conversationChanges(since:)` (`ConversationJournal`, last 64 revisions) = items (absolute index) + tool ids each publish changed; snapshot, `conversationCleared`, `loadOlder` prepend = reset (nil: rebuild). A new `AgentEvent` that edits an item or a tool's result/activity in place must be noted in `ConversationJournal.note`, or incremental transcripts miss it (#628).

- ONE stored `Conversation` (`state`). Events wait in `pending`; a flush (`flushInterval`, every event kind, deltas or not) folds them into `state` in place, noting each in `ConversationJournal`, then `journal.commit()` inside `withMutation(\.conversation)`.
- `conversation` and `conversationRevision` are computed (`access(\.conversation)`), notified only by `publish()`. `publish()` with nothing new (`needsPublish` false) does nothing: no revision.
- Never keep a second copy of the conversation (no `working` mirror): a shared items buffer makes the next event copy every item. Pinned by `AgentSessionPublishTests.streamingFlushesNeverCopyTheItems` (`itemsBufferAddress`).
- Never mutate `state` outside fold / snapshot / `loadOlder` prepend followed by `publish()`: a view re-rendering between flushes (typing, scrolling) must see exactly the published revision, or `IncrementalTranscript` builds rows against the wrong revision.
- `loadOlder` folds pending events before prepending (their journal notes index the window they land in).
- Snapshot (resubscribe) drops `pending` (the snapshot holds them), resets the journal.
- Hidden (`setShown(false)`: `RefCountedSessions` released the last lease into the warm list; `setShown(true)` on re-acquire): no flush timer, no notifications except `tasks`. `taskUpdated` folds at once and syncs `tasks` (stored, observed; the workspace Tasks menu counts a hidden agent's running tasks via `existing()`). Past `hiddenFoldLimit` (512) pending events it folds silently (no commit). Showing publishes once. Side state (`slashCommands`, `stoppingTasks`, `questionDrafts` pruning) catches up at that publish.
- Other `FollowingSession`s ignore `setShown` (protocol default).
