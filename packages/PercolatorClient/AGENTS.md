# PercolatorClient

`DaemonClient`, `DaemonStore` (+`TrustCenter`), per-session models, `Hosts/`. Daemon-side counterparts: `PercolatorCore/.../Remote/AGENTS.md`, `.../Notifications/AGENTS.md`, `.../Browser/AGENTS.md`.

Detail for bullets marked (D): `docs/internals/client.md` section "Invariant detail" (verbatim originals).

## Invariants

- `HostID` not unique across Macs: anything resolving a host from an id carries a `HostRef`.
- `DaemonClient`: an event may arrive BEFORE the response that caused it. Agent subscribe accepted in `receive` with its response, never after `subscribe` resumes (#1136). No task holds the client across a suspension (terminal input `TerminalInputQueue`, Mutex; output `docs/internals/terminal-output.md`). Dropped without `close()` -> plain `deinit` (NEVER `isolated`: #1093 runtime abort) ends what `finishStreams` does; a new registry goes in both + `openOneStreamOfEachKind`.
- `DaemonStore` is the ONLY mirror of daemon state; changes only from Welcome or an event. Exceptions (answers that upsert): `refreshRemote`/`configureRemote`/invitation calls, `renameSession`, `clearAgent`/`setAgentSettings`/`setAgentProvider`/`updateProjectSetting`/`setPanelSetting`, `removeProject`, `checkProviders`; `createSession`/`forkSession` insert only if the event hasn't arrived. Anything new: plain request, event updates the mirror.
- Remote stores (`HostsStore.makeRemoteStore`, `cleansNames: true`) clean names via `RemoteNames` in `adopt`, `apply`, `send`, notification `receive`; This Mac's doesn't. A new wire field holding a shown name/title goes into `RemoteNames`.
- Sessions: every write via `applySessions`. Context: `context(ofAgent:)`. `sidebarSessions` wakes only on a changed `SidebarModel.footprint`: a `Session` field `SidebarModel` reads goes into `Footprint` (`SidebarFootprintTests`). Observed code uses a narrow read (`DaemonStore+SessionReads.swift`), never `sessions`/`sessionsByID`; new need = `SessionProjection` + `DaemonStoreProjectionTests`.
- `sidebar`: `adopt` sets it BEFORE `.connected`; every change via `setSidebar`. Client never sorts except `SidebarLayout.effective`. `SidebarReorder` indexes against the layout with the moved item removed; callers pass raw `store.sidebar`. `applySidebar` calls sent one at a time. Spaces (#1579): read `docs/internals/client.md` Spaces before changing the shown space, its last selection or per-space counts.
- Project workspace (ADR 0067): a new list or count of sessions leaves it out, a needs-you one keeps it (not Overview's "Live sessions"); its Overview tab exists only in the store's mirror (`mirrored`, `LayoutOp.withoutOverview`): a new request carrying a tab index in main translates it; read `docs/internals/client.md` Project workspaces.
- Protocol window (ADR 0036): read `docs/internals/client.md` Protocol window before changing request gating or older-daemon restart.
- Mismatch drain (#494, hook stores only), drain hold (#1248) (D).
- `AgentSession.questionDraft` = the ONE home of the question card's answers, every pending question request on one card (#1703; never view `@State`; shared by every window, not persisted); follows the pending requests in `syncQuestions()`; answer it only with `submitQuestions()`.
- `AgentSession`: one stored conversation, never a second copy. A new `AgentEvent` editing an item or tool result/activity in place must be noted in `ConversationJournal.note`. Read `docs/internals/agent-session.md` before changing publish/fold/`setShown`/the journal.
- `Session.firstPendingRequest` = the ONE current-request rule of a session as a whole (row, needs-you count); one agent's = `pendingRequest(of:)`. Request ids are an agent's own: answers (`respondToPending`, `replyToPending`) always name the agent.
- `ProviderInfo.effective(_:)` = ONE rule for UI provider info. `ProviderAvailability` reads RAW `DaemonStore.providers`; empty list = no block. Wording via `ProviderLoss.block`/`explanation`. `ProviderLossTracker`: first non-empty list = baseline per connection; `forget(host:)` on host removal/store replacement. Configured-default sites stay `defaultProvider ?? .claude`.
- Hierarchy, selection/history, `layout.revealed`/`disk.lowSpace` one-shots, `ClientSceneState.reveal` (D): `ClientSceneState.selection` = session XOR project; client-only; `reveal` = ONE apply rule; `detachSession(DetachConfirmation)` always person-confirmed.
- Tab drag (macOS 27 SwiftUI): read `docs/internals/client.md` Tab drag before changing drop routing.

## Recipe: new wire request (client side)
1. Method on `DaemonClient` in `DaemonClient+X.swift`. `DaemonLink` only if models need a fake.
2. Plain request on `DaemonStore` (`DaemonStore+X.swift`): `.failure` -> throw the `ProtocolError`, other answer -> `unexpectedResponse`, no link -> `connectionClosed`.
3. State change arrives by event; mirror in event handling and Welcome `adopt`.
4. Pushed stream: register the stream BEFORE the subscribe request (refused -> drop stream), `bufferingNewest(n)`, second follow of one session ends the first, unfollowed pushes ignored, `finishStreams` finishes all. Unsubscribe from an unstructured task.

## Recipe: new per-session model (`AgentSession`, `TerminalSession`, `DiffSession`, `FilesSession`, `PortsSession`, `SimulatorSession`, `BrowserTabModel`, `BrowserMediaSession`)
- Shared via `*Registry(store:)` (`RefCountedSessions`; last release stops + unsubscribes); registries live in PercolatorUI `HostScope`.
- Take `topic: SessionTopic?`, hold via `TopicHold`: `join()` before each subscribe, `notSubscribed` -> `rejoin()` + backoff, `stop()` -> unsubscribe then `leave()`. `joinsTopics: false` for stores on the local socket. `resendTopics` runs before a new link is exposed.
- Run loop (`PortsSession`): phase `loading`/`live`/`reconnecting`/`.unavailable`; `notFound`/`invalidRequest` -> `.unavailable`, no retry; else `.reconnecting` + `Backoff`; `maxQuietResubscribes` 3. Hold the model weakly in the loop.
- Stale answers: generation/sequence counters; apply only if newest.
- `stop()` never awaits something a hung request could block (`attachWaitLimit`, `farewellLimit` 1 s).

## Files / Editor
- `FileTreeModel`: one per Files tab; `selection` is a file only; NUL-prefixed truncation row; `ClientError` never shown; `stop` never cancels spawned tasks (D). `FilePreviewSession`: read `docs/internals/client.md` File preview before changing its loop.
- `EditorSession` (ADR 0038) = THE editor model for every host, one per (session, stored path) via `EditorSessionRegistry`. `DaemonClient` registers the buffer stream with the `editor.open` ANSWER (`acceptEditorOpen`, in `receive`); stream is `bufferingOldest` (the recipe's exception). `unsupported` open -> `.unsupported`, no buffer -> `.previewOnly` (host keeps `FilePreviewSession`). Read `docs/internals/client.md` Editor before changing acks, queue, rebase, selection or stop.

## Notifications / Push
- `follow(notifications:)` ONE stream registered before subscribe; `syncNotifications` after each `adopt`, chained so newest wins. `notificationEvents` has exactly ONE long-lived consumer (PercolatorUI `NotificationController`); two iterators crash. No client-side policy (D).
- Push, activity (`Activity/`): read `docs/internals/push.md` Phone side / Away routing before changing `Push/`, `DaemonStore+Push` or push keys in `HostRegistry.remove`.

## Browser
- Store browser requests bracket the tab's session topic per call; a tab model holds `SessionTopic` for its lifetime. `linkGeneration` +1 per adopted link.
- `BrowserURL.loopbackHost` = ONE loopback rule (SECURITY: host pages can hand the tab any link). On `percentEncodedHost`, any `%` refused; only `localhost`, `*.localhost`, dotted-decimal 127/8 (no leading zeros), `::1`. Never loosen.
- `setBrowserAppearance` plain request (nil clears). Read `docs/internals/client.md` Browser tab model before changing geometry/input queue/context/inspector. Native UI refusal = `.dismiss` for every kind (never `.allow(false)`: DENY sticks to the origin; only the person's Deny).
- `SimulatorDevice.ownedBySession`, `checkout`, `project` only come with `simulator.list` (the picker's short names need them): re-mark pushed state (`refreshOwnership`). `BrowserMediaSession`/`SimulatorSession`: `stop()` waits (bounded) for in-flight attaches before ONE detach; `tabGone` is NOT "tab closed"; `SimulatorLane` acks EVERY current-stream frame (else the 2-frame credit deadlocks), never stale-epoch; `SimulatorInput`: `up` for a sent `down` always goes. Read `docs/internals/client.md` Browser media / Simulator before changing them.

## Misc
- `LinkLog` = THE link lifecycle log (`.notice`); interpolate ids/names/counts/errors `.public`; never prompts, text, tokens, keys, payloads; logs stay under `dev.percolator.*` (D).
- `DaemonStore.isUnverified`; `PersonVerification` = ONE wording; unverified welcome reconnects ONCE with fresh ticket (D).
- `ArchiveFlow` + `ChildArchivePrompt` are THE archive flow; apps only present. Spawn plans: read `docs/internals/client.md` Spawn plans.
- `pendingPersonApprovals` (ADR 0005): applied before the seq guard, reset by `adopt`, answered through `answerPending` (D).
- Attachments: `AttachmentUploads` per agent via registry (not `RefCountedSessions`); `relocate(to:move:)` = the ONE project switch; `ComposerAttachments.tokenRegex` = the one token rule (D). Read `docs/internals/client.md` Attachments before changing upload chunks/errors, previews, image-size runs.
- `PendingRoutes`: app-wide one-shots (selection, invitation bearer token never persisted, remote, session and issue links waiting `remoteWait` for hosts); `AppURLRoute` takes the app's scheme (D). `GitRemoteRoute.resolve` = THE remote-to-project rule over hosts: an origin host searches and adds only there (#1411).
- Slots: `SlotQueue.status(for:)` reads an `ObservedCells` cell per session; never derive row status from `snapshot` in a row body; transcript reads `agentStatuses(for:)` (every agent job, #1140). Queue views read `SlotQueue.shown` (narrow), never `snapshot` (changes every 5 s with a booted simulator; only an open simulator detail does, #1308): a new drawn simulator field goes into `shownSnapshot`. No slot "finished" notices (#1366). Read `docs/internals/client.md` Slot timelines before changing follow/buffering/retry.

## Hosts
- Demo (`PercolatorDemo`, Protocol + Client only): read `docs/internals/client.md` Demo host. Names: read Host names. Routes race (only the first key-checked route says hello), lifecycle (never starts/reconnects a `.blocked` or `.awaitingPairing` host), probes: read Hosts: connecting. Silent links: read `docs/internals/link-liveness.md`.
- Keychain reads per connect via `HostRegistry.readHeaders` (`@concurrent`), never `headers(for:)`; `DeviceIdentity` actor; writes on main.
- One `DaemonStore` per host (This Mac first; `local == nil` on iOS). `DeviceIdentity` Noise key NEVER replaced (unpairs every host); iOS `HostStorage.appGroup` missing container throws, `DeviceIdentityError` permanent; only `reset()` mints (D).
- Connector pins host key on first use; changed key/denied pairing -> `.blocked` until `retrust`/`reconnect`. Routes 1-8 (`maxRoutes` = `PairingLink.maxURLs` = Core `InvitationURLs.maxRoutes`); `LANRoutes.kept` (D).
- `RouteProbe` = TCP connect only, never gates a connect; before Pair only `RouteKind.probesUnasked` routes are probed (never `*.ts.net`: Funnel is public; #532 IP leak).
- Invitation token lives ONLY in a `PairingInvitationBox` on the first connector (never `hosts.json`/Keychain/logs) (D).
