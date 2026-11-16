# Session upserts and context usage (#630)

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
- Disk: the project goes into `unsavedContexts`; one deferred write `contextSaveDelay` (5 s) later (`saveContexts`), skipped if any `writeSessions` of the project ran in between. A crash loses at most that much; the next rebuild reseeds used tokens from the transcript.
- Client: `DaemonStore.agentContexts` (`ObservedCells` per agent) set from every sessions write and from `agent.context`; `context(ofAgent:)` reads it. The mirrored session's `Agent.context` lags until its next upsert. The Mac status bar reads the cell itself (`AgentSurfaceView(context:)` -> `StatusBar` -> `StatusBarModel.Input.reading`).

## Encode once (`SharedEvent`)
- `EventHub.subscribeShared()` (connection loops only) delivers one `SharedEvent` per event to all of them; `frame(.full|.withoutBrowserContext)` encodes under its lock the first time, later callers reuse it.
- `DaemonServer.eventFrame` picks the form: `withoutBrowserContext` for remote, tool and unverified-local (browser page events) connections; per-connection rewrites (remote `devices` marking, a withheld invitation) encode alone and are never cached.
