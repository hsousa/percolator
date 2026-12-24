# Session upserts, context usage (#630) and write-behind persistence (#646, #1001)

`StateStore` (`packages/PercolatorCore/Sources/PercolatorCore/State/StateStore.swift`) and the server's event forwarding.

## Coalescing (`publishUpsert`)
- Per session, an optional window (`upsertWindows[id]`): `edge` = the last published upsert minus its quiet fields (`edge(of:)`), `held` = the newest upsert not yet published.
- No window: publish at once, open one (`startUpsertWindow`: a task sleeps `upsertWindow`, 75 ms by default, on the injected clock, then `endUpsertWindow`).
- Window open, same `edge`: hold it (replaces an older held one). Different `edge`: publish at once (drops the held one: it carries an older copy of the same session), window stays open.
- Window end: held -> publish it, open the next window; none held -> close.
- Quiet fields: `lastActivityAt`, `git`, `terminals`, `browserTabs`, `simulatorTabs`, `previewTabs`, `retitle`, each agent's `context`, `promptedAt` and `activeAt`. Everything else (status, unread, agents, layout, name, account, workspace) is an edge: `HostNotifier`'s policy and a person's clicks never wait on a window. Opening/closing a tab or terminal also changes `layout`, so it is never held.
- Every other hub publish goes through `publish(_:)`: first the held upserts of the sessions the event names (`sessions(concernedBy:)`: `agent.context`, `session.removed`, `browser.tabState`, `layout.revealed`, a removed project's sessions), so the event never overtakes their state. Host-wide events and other sessions' events leave a held upsert waiting for its window. Upserts of different sessions may reach clients in another order than their changes (independent state).
- Seq: a held upsert gets its seq when it goes out. A Welcome taken meanwhile already reflects it (`welcomeState` reads memory); the late upsert re-applies the same state.
- `upsertWindow: .zero` = no coalescing (tests counting publishes; `StateStoreTests`, `SidebarStoreTests`, three `TerminalSupervisorTests`).
- Perf: a held upsert's `session.upserted` signpost carries cause `held`.

## Context usage (`updateAgentContext`)
- `.contextUsage`/`.contextWindow` (`AgentSupervisor.record`) set `Agent.context` in memory and publish `agent.context` (`AgentContext`), never `session.upserted`.
- Disk: write-behind like any quiet session change (below). A crash loses at most `saveDelay`; the next turn's usage report restores used tokens.
- Client: `DaemonStore.agentContexts` (`ObservedCells` per agent) set from every sessions write and from `agent.context`; `context(ofAgent:)` reads it. The mirrored session's `Agent.context` lags until its next upsert. The composer's toolbar row reads the cell itself (`AgentSurfaceView(context:)` -> `ComposerToolbar` -> `StatusBarModel.Input.reading`).


## Write-behind persistence (#646, #1001: rows in the daemon database)
- Rows: `project`, `session`, `sidebar` (`PercolatorStore/AGENTS.md`); each write is one transaction on the actor's own queue. No database (newer schema, open failure) = memory only: nothing written, nothing scheduled, nothing swept.
- Immediate (before memory, throws): project rows (folder made first), sidebar, `insert`, `removeSession` (row delete; memory dropped even if it fails), a session status change into or out of `.creating`/`.archived`/`.missing` (`persist`; `reconcile` drops a `.creating` session after a crash), and `updateSession(durable: true)`: minted conversation id and terminal records before their spawn, a branch rename (failure renames the branch back). A session's row is its whole state, layout and tabs included: an immediate write takes its own pending changes (`markClean`), never another session's.
- Everything else (`updateSession`, `applyLayout`, tab ops, `updateAgentContext`, idle/running/waiting flips): memory + publish at once, `markDirty` (`dirtySessions`). The first change while nothing is dirty schedules one deferred write (`saveTimer`, cancelled once nothing is dirty or by `flush`) `saveDelay` (2 s) later on the injected clock (throttle, not a resetting debounce): it encodes only the dirty sessions and commits them all in one transaction, all projects together.
- Coalescing vs transaction cost (rechecked #1001): held upserts are publish-only; at most one deferred transaction per `saveDelay`, so neither waits on the other.
- `removeProject`: one transaction (project row delete, sessions cascade, pruned sidebar) = commit point; dirty sessions of it dropped; folder deleted after, best effort. `load` deletes every `projects/<name>/` no project row names (older daemon's files, a removal cut short), `sidebar.json`, `removed-projects/`.
- Failed deferred write: logged, kept dirty, retried after `saveDelay` x 2^streak (2…32, `failureStreak`, reset by a committed one). `Daemon.stop`: `flush()` first, `close()` last, before the lock goes: flushes, then no deferred write is scheduled or retried (another daemon may own the home).
- Tests: `flush()` before reading rows (`StateRows`) or reloading; `ManualClock` counts the pending save as one sleeper (`pendingSaves` 0/1); `StateRows.failWrites` makes a table's writes fail.

## Encode once (`SharedEvent`)
- `EventHub.subscribeShared()` (connection loops only) delivers one `SharedEvent` per event to all of them; `frame(.full|.withoutBrowserContext)` encodes under its lock the first time, later callers reuse it.
- `DaemonServer.eventFrame` picks the form: `withoutBrowserContext` for remote, tool and unverified-local (browser page events) connections; per-connection rewrites (remote `devices` marking, a withheld invitation) encode alone and are never cached.

## Overflow (#650)
- Each hub subscriber owns its queue (`HubSubscriber`, read through `AsyncStream(unfolding:)`); `EventHub.defaultCapacity` 1024.
- Full queue: `EventHub` subscribers (plain and shared) drop every queued event a newer one (the incoming one included) supersedes: same `EventHub.CoalescingKey` (`session.upserted` per session, `agent.context` per agent, `browser.tabState` per tab) and no barrier between. The rest keep their order.
- Barriers (`EventHub.coalescingBarrier`, exhaustive): an event about a session (`agent.context`, `browser.tabState`, `layout.revealed`, `session.removed`, `browser.viewer`, browser approval) keeps that session's older upserts (`StateStore.publish(_:)` sends it after them on purpose); `project.removed`, `sidebar`, person approval keep all. A new `Event` case must pick one.
- Stays connected only if that leaves `max(1, capacity / 16)` free (amortises the O(capacity) scan); else the stream finishes after draining the queue, the client reconnects and resyncs.
- Seq gaps from dropped upserts are fine: clients only skip `seq <= lastSeq`.
- Ending: stream released (closure-held `Lifetime` deinit) or consumer cancelled -> `end()` flags it; the hub drops it at its next lock. `ConversationHub` uses the same queue without a key (overflow cuts off), with a merge rule (#647, `ConversationHub.mergeDelta`): a delivery while the consumer isn't parked folds a `blockDelta` into the newest unread one of the same block (message, index, kind; newer seq; text <= `maxMergedDeltaBytes` 64 KiB), so a busy socket gets one frame per block instead of one per delta. A merged element weighs the deliveries it holds: `capacity` still bounds deliveries behind, so a stuck peer is cut off as before.
