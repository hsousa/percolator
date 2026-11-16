# Session upserts, context usage (#630) and write-behind persistence (#646)

`StateStore` (`packages/PercolatorCore/Sources/PercolatorCore/State/StateStore.swift`) and the server's event forwarding.

## Coalescing (`publishUpsert`)
- Per session, an optional window (`upsertWindows[id]`): `edge` = the last published upsert minus its quiet fields (`edge(of:)`), `held` = the newest upsert not yet published.
- No window: publish at once, open one (`startUpsertWindow`: a task sleeps `upsertWindow`, 75 ms by default, on the injected clock, then `endUpsertWindow`).
- Window open, same `edge`: hold it (replaces an older held one). Different `edge`: publish at once (drops the held one: it carries an older copy of the same session), window stays open.
- Window end: held -> publish it, open the next window; none held -> close.
- Quiet fields: `lastActivityAt`, `git`, `terminals`, `browserTabs`, `simulatorTabs`, `previewTabs`, `retitle`, each agent's `context`. Everything else (status, unread, agents, layout, name, account, workspace) is an edge: `HostNotifier`'s policy and a person's clicks never wait on a window. Opening/closing a tab or terminal also changes `layout`, so it is never held.
- Every other hub publish goes through `publish(_:)`: first the held upserts of the sessions the event names (`sessions(concernedBy:)`: `agent.context`, `session.removed`, `browser.tabState`, `layout.revealed`, a removed project's sessions), so the event never overtakes their state. Host-wide events and other sessions' events leave a held upsert waiting for its window. Upserts of different sessions may reach clients in another order than their changes (independent state).
- Seq: a held upsert gets its seq when it goes out. A Welcome taken meanwhile already reflects it (`welcomeState` reads memory); the late upsert re-applies the same state.
- `upsertWindow: .zero` = no coalescing (tests counting publishes; `StateStoreTests`, `SidebarStoreTests`, three `TerminalSupervisorTests`).
- Perf: a held upsert's `session.upserted` signpost carries cause `held`.

## Context usage (`updateAgentContext`)
- `.contextUsage`/`.contextWindow` (`AgentSupervisor.record`) and the rebuild's `seedStatus` set `Agent.context` in memory and publish `agent.context` (`AgentContext`), never `session.upserted`.
- Disk: write-behind like any quiet session change (below). A crash loses at most `saveDelay`; the next rebuild reseeds used tokens from the transcript.
- Client: `DaemonStore.agentContexts` (`ObservedCells` per agent) set from every sessions write and from `agent.context`; `context(ofAgent:)` reads it. The mirrored session's `Agent.context` lags until its next upsert. The Mac status bar reads the cell itself (`AgentSurfaceView(context:)` -> `StatusBar` -> `StatusBarModel.Input.reading`).


## Write-behind persistence (#646)
- Immediate (on the actor, before memory, throws): project files, sidebar, `insert`, `removeSession`, a session status change into or out of `.creating`/`.archived`/`.missing` (`persist`; `reconcile` drops a `.creating` session after a crash), and `updateSession(durable: true)`: minted conversation id and terminal records before their spawn, hand-off `setMode`, a branch rename (failure renames the branch back). Each `writeSessions` holds every change memory had: clears the project's pending write.
- Everything else (`updateSession`, `applyLayout`, tab ops, `updateAgentContext`, idle/running/waiting flips): memory + publish at once, `markDirty`. The first change of a clean project schedules one write (a timer task in `dirtyProjects`, cancelled when an immediate write, `flush` or the project's removal takes the changes) `saveDelay` (2 s, `defaultSaveDelay`) later on the injected clock (throttle, not a resetting debounce: ≤ 1 write per project per `saveDelay`). At fire time the actor only snapshots `sessions(in:)`; `SessionsFileWriter` encodes and writes on its own serial queue.
- Ordering: every sessions write carries `writeSeq` (assigned on the actor, in order); the writer holds one lock across each write and skips one not newer than the last written for its project. `removeProject` calls `writer.forget` before moving the folder (no later write recreates it); a failed move calls `writer.remember` and keeps the pending changes.
- Failed deferred write: logged, retried after `saveDelay` x 2^streak (2…32, `failureStreaks`, reset by a written one). `Daemon.stop`: `flush()` first (a stop past `ShutdownCoordinator`'s timeout is force-stopped and never reaches the end), `close()` last, after every session writer stopped and before the lock goes: flushes, then no deferred write is scheduled or retried (another daemon may own the home).
- Tests: `flush()` before reading the file or reloading; `ManualClock` counts the pending save as one sleeper (`pendingSaves`); `settleWrites()` waits for the queue.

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
