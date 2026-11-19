# PercolatorClient

`DaemonClient`, `DaemonStore` (+`TrustCenter`), per-session models, `Hosts/`. Daemon-side counterparts: `PercolatorCore/.../Remote/AGENTS.md`, `.../Notifications/AGENTS.md`, `.../Browser/AGENTS.md`.

## Invariants

- `HostID` not unique across Macs: anything resolving a host from an id carries a `HostRef`.
- `DaemonClient`: an event may arrive BEFORE the response that caused it. No task may hold the client across a suspension (terminal: input `TerminalInputQueue`, Mutex; output `docs/internals/terminal-output.md`). Dropped without `close()` -> `isolated deinit` runs `finishStreams`.
- `DaemonStore` is the ONLY mirror of daemon state; it changes only from Welcome or an event. Allowed exceptions (answers that upsert): `refreshRemote`/`configureRemote`/invitation calls, `renameSession`, `clearAgent`/`setAgentSettings`/`setAgentProvider`/`updateProjectSetting`, `removeProject`, `checkProviders` (sets `providers`, #457); `createSession`/`forkSession` insert only if the event hasn't arrived. Anything else new: plain request, let the event update the mirror.
- Remote names (#534): remote stores (`HostsStore.makeRemoteStore`, `cleansNames: true`) clean names/titles via `RemoteNames` (`DeviceName.cleaned`) in `adopt`, `apply`, `send` and notification `receive`; This Mac's store doesn't. A new wire field holding a name or title shown in UI: add it to `RemoteNames`.
- Sessions (#627): every write via `applySessions` (cost = changed sessions). Context (#630): read `context(ofAgent:)`. `sidebarSessions` wakes only on a changed `SidebarModel.footprint`: a `Session` field `SidebarModel` reads goes into `Footprint` (`SidebarFootprintTests` flags unclassified fields). #636: observed code (bodies, `Observations`) uses a narrow read (`DaemonStore+SessionReads.swift`), never `sessions`/`sessionsByID` (wake on any change); new need = `SessionProjection` + `DaemonStoreProjectionTests`.
- `sidebar`: `adopt` sets it BEFORE `.connected` (Mac drops collapse keys of unknown groups on `.connected`). Every change via `setSidebar`. Client never sorts except `SidebarLayout.effective` (in `SidebarModel`). `SidebarReorder` indexes against the layout with the moved item removed; callers pass raw `store.sidebar`, never `effective`. `applySidebar` calls are sent one at a time.
- Mismatch drain (#494, hook stores only): one flagged hello asks (policy or `requestRestartWhenIdle()`); a busy `drain` is polled, never hooked; idle/ended -> hook (policy replaces an idle drain).
- Question drafts (#594): `AgentSession.questionDrafts` (request id -> `QuestionDraft`) = the ONE home of a question card's answers (never view `@State`; shared by every window, not persisted). A draft lives only while its request is pending with the draft's questions: pruned in `publish()`, other writes dropped. Lost when the session leaves the warm registry (as its transcript).
- `AgentSession` (#628, #637): one stored conversation, never a second copy. A new `AgentEvent` editing an item or a tool's result/activity in place must be noted in `ConversationJournal.note` (else incremental transcripts miss it). Read `docs/internals/agent-session.md` before changing publish/fold/`setShown`/the journal.
- `Session.firstPendingRequest` = the ONE current-request rule (row, notification policy, `currentRequestID`, `respondToPending` -> `.notLoaded`/`.stale`/`.sent`).
- `ProviderInfo.effective(_:)` = ONE rule for UI provider info. `ProviderAvailability` reads RAW `DaemonStore.providers`, never `effective`; empty list = no block (no flash). Wording shared with the Mac loss alert via `ProviderLoss.block`/`explanation`. `ProviderLossTracker`: first non-empty list = baseline per connection; empty ignored; `forget(host:)` on host removal/store replacement/before a connection's first list. Configured-default sites stay `defaultProvider ?? .claude` on purpose.
- `layout.revealed` (#67): one-shot, never mirrored/replayed; `layoutReveals()` = any number of streams. `ClientSceneState.reveal` = ONE apply rule: only the shown host+session, surface must be in the session's layout, selects via `select`, never touches `focus`/host/session.
- macOS 27 SwiftUI tab drag: a release runs on the SOURCE strip's `reorderContainer` (`TabDropRouting.reorderRelease`, live `TabDragState.target`) or on another strip's `dropDestination` (drag state usually cleared: slot from the drop location; SwiftUI's `reorderDestination` is nil across strips). The latch keeps it one batch.

## Recipe: new wire request (client side)
1. Method on `DaemonClient` in `DaemonClient+X.swift` (main file near SwiftLint length limits). `DaemonLink` only if models need a fake; protocol-extension default may throw `unexpectedResponse`.
2. Plain request on `DaemonStore` (`DaemonStore+X.swift`): `.failure` -> throw the `ProtocolError`, other answer -> `unexpectedResponse`, no link -> `connectionClosed`.
3. State change arrives by event; mirror in event handling and Welcome `adopt`.
4. Pushed stream: register the stream BEFORE the subscribe request (refused -> drop stream), `bufferingNewest(n)`, second follow of one session ends the first, unfollowed pushes ignored, `finishStreams` finishes all. Unsubscribe from an unstructured task.

## Recipe: new per-session model (`AgentSession`, `TerminalSession`, `DiffSession`, `FilesSession`, `PortsSession`, `SimulatorSession`, `BrowserTabModel`, `BrowserMediaSession`)
- Shared via `*Registry(store:)` (`RefCountedSessions`; last release stops + unsubscribes; some no warm capacity); registries live in the app's host scope (PercolatorUI `HostScope`).
- Take `topic: SessionTopic?`, hold via `TopicHold`: `join()` before each subscribe, `notSubscribed` -> `rejoin()` + backoff, `stop()` -> unsubscribe then `leave()` (root: never `sub` by hand). `DaemonStore` topic requests chained per session (`topicTails`); `followSession` counted. `joinsTopics: false` for stores on the local socket (This Mac, menu bar helper). `resendTopics` runs before a new link is exposed.
- Run loop (`PortsSession`): follow -> phase `loading`/`live`/`reconnecting`/`.unavailable`. Subscribe `notFound`/`invalidRequest` -> `.unavailable`, no retry. Other failure/ended stream -> `.reconnecting` + `Backoff`; a stream that ended with no batch counts toward `maxQuietResubscribes` (3) before backoff, a batch resets it. Hold the model weakly in the loop.
- Stale answers: generation/sequence counters (`readID`, `attachSeq`, per-folder); apply only if still newest.
- `stop()` never awaits something a hung request could block (bounded: `attachWaitLimit`, `farewellLimit` 1 s).

## Files (`FilesSession`, `FileTreeModel`)
- `FileTreeModel`: one per Files tab instance. `selection` is a file only (folder/truncation row select = no-op). Truncation note row path is NUL-prefixed, never an entry. Reveal loads expanded children parents-first; a relisted shown folder reveals only children (never re-loads itself: no retry loop). Reads: `ClientError` is never shown (re-read on next `Change`); `readID` drops stale answers. `stop` never cancels spawned tasks (a folder load may be shared). View entry points `choose`/`chooseResult`/`toggleNow` use `Task.immediate`.
- `FilePreviewSession` (#476): one per (session, stored path) via `FilePreviewRegistry`; nothing stored after `stop`. Read `docs/internals/client.md` File preview before changing its read/watch/chunk loop.

## Notifications (#177)
- `follow(notifications:)` ONE stream registered before subscribe; `updateNotifications` keeps it (empty kinds unsubscribes). `DaemonStore.syncNotifications` runs after each `adopt` (before the connect-time remote refresh, on purpose) and on filter change, chained so newest wins; a filter already sent on this link isn't re-sent. `notificationEvents` has exactly ONE long-lived consumer (PercolatorUI `NotificationController`): two concurrent iterators crash; it must not retain the store. No client-side policy.

## Browser (#255, #319, #323, #344)
- `DaemonStore` browser requests bracket the tab's session topic per call (counted). A tab model holds `SessionTopic` for the tab's lifetime (input/geometry add no sub/unsub). `linkGeneration` +1 per adopted link (a new link views no tab).
- `BrowserURL.loopbackHost` = ONE loopback rule (SECURITY: a host page can hand the tab any link). Judged on `percentEncodedHost`, any `%` refused; only `localhost`, `*.localhost`, dotted-decimal 127/8 IPv4 (no leading zeros), `::1`. Never loosen.
- `setBrowserAppearance(tab:appearance:)` (v79): plain request (nil clears); the stored value arrives with `session.upserted`.
- `BrowserTabModel`: geometry one in flight, newest wins, epoch-guarded resends (resends fire only on context changes, never from a resend's own failure). Context change: drop queued input, queue closing edges for gestures already started, re-send focus. Input queue caps 256 (shed oldest motion) / 1024 hard (never shed an edge unless all are edges). Native UI refusal = `.dismiss` for every kind (never `.allow(false)`: DENY sticks to the origin; only the person's Deny).
- Inspector (#417): `BrowserTabKey.surface` (`.page` default) = one model per surface. `.inspector` model: context from `tab.inspector?.contextID`; geometry/input (closing edges too)/viewer attach carry `surface: .inspector` (`wireSurface`; page sends nil); never presents native UI. `browserViewerEvents(for:surface:)` delivers only that surface's events (nil = page). `open|closeBrowserInspector` plain requests. `BrowserMediaSession` over an `.inspector` key (#418) sends `surface: .inspector` on attach/detach/remote input (page: nil); `setSurfaceSize` = inspector pane `browser.geometry` while streaming, one in flight, newest wins, again per lane (page: no-op, never resized remotely).

## Browser site approval (#321, `DaemonStore+BrowserSites.swift`)
- `pendingBrowserApprovals` (arrival order) = `browser.approval` by request id (duplicate ignored) minus `browser.approval.resolved` (unknown id fine). `apply` handles both BEFORE the `seq > lastSeq` guard: the hello replay carries seq == welcome.seq; idempotent. `adopt` resets the list (new link's replay refills).
- `answerBrowserApproval(id, answer)` removes the row at once, restores it at its index on failure, except `notFound` (stays removed); never restores when `linkGeneration` changed or a `resolved` for the id arrived meanwhile (`answeringApprovals`/`resolvedWhileAnswering`).
- `browserSiteGrantList(project:)` returns `persisted` (false = daemon keeps decisions for its run only: UI must say so); `browserSiteGrants`, `revokeBrowserSite`, `clearBrowserSiteData` plain requests. `.browserApproval` notification -> `SessionNotification.Kind.browserApproval` (`title` = site).

## Person verification (#561)
- `DaemonStore.isUnverified` = the link's `Welcome.unverified` (false when stopped). `SocketConnector` with a `personTicket` source: an unverified welcome is closed and connected ONCE more with a fresh ticket (second answer stands); each nil-ticket reason logged (`dev.percolator.client`/`person`). `PersonVerification` = ONE wording (`refusal`, `banner`); `AgentSession.failure` maps `personRequired` to `refusal`.

## Person approvals (#492, ADR 0005; `DaemonStore+PersonApprovals.swift`)
- `pendingPersonApprovals` = `person.approval` by id minus `.resolved`, applied before the seq guard (hello replay), reset by `adopt`: same rules as `pendingBrowserApprovals`. `answerPersonApproval(id, allow:)` = same remove/restore rules: both go through `answerPending` (`DaemonStore+PendingAnswers.swift`), own in-flight sets. `PendingRoutes.requestHost`/`takeHost` = host-only one-shot (a person approval click). No `NotificationKind`: clients notify from the list (PercolatorUI `PersonApprovalNotifier`).

## Browser media, Simulator (#289, #290, #317, #348, #351)
- `BrowserMediaSession`, `SimulatorSession`: `stop()` waits for in-flight attaches (bounded) before ONE detach; a detach could overtake an attach. `tabGone` is NOT "tab closed". `SimulatorLane` acks EVERY current-stream frame the sink handled (else the 2-frame credit window deadlocks), never stale-epoch frames. `SimulatorInput`: an `up` for a sent `down` always goes; seq `reset()` only on a different connection object. Read `docs/internals/client.md` Browser media / Simulator before changing media attach/detach, the lane, `SimulatorSession` attach/stop, full screenshots or `SimulatorInput`.

## Attachments (#130, #271)
- `AttachmentUploads` per agent via registry (not `RefCountedSessions`: uploads outlive tab leases); holds the session topic while any upload runs. An image-size run replaced/cancelled still `leaveIfIdle()` (else the topic leaks).
- `ComposerAttachments.tokenRegex` = the one token rule (`[Image #n]`/`[File #n]`; PercolatorUI uses it). <=20 items; numbers only grow.
- Read `docs/internals/client.md` Attachments before changing upload chunks/errors, `AttachmentPreviews` caching or image-size runs.

## App routing (ADR 0002)
- `PendingRoutes`: app-wide one-shot selection (`HostSession`) + invitation link (bearer token: dropped after `invitationLifetime`, never persisted, never connects). `AppURLRoute` takes the app's scheme (never a package `#if DEBUG`); `slot-job?id=<pool>:<seq>` (#707): This Mac only, `isJobID`. `SessionLease` releases to the registry it came from (survives a host scope swap).

## Slots
- `SlotQueue.status(for:)` reads an `ObservedCells` cell per session (#633): a push wakes only sessions whose status changed. Never derive a row's status from `snapshot` in a row body.
- Timelines (#706): `followSlotTimeline(job:)` per job; early deltas held, then only the answer's `followID` kept. `bufferingOldest(512)`: a consumer that far behind loses the stream, never single deltas. `SlotTimeline` (`SlotTimelineRegistry`): snapshot replaces, deltas append (`maxLines` -> `linesSkipped`); weak loop; `stop()` unfollow <= `farewellLimit`; ended -> unfollows, keeps content; `notFound`/`invalidRequest` -> `.unavailable`, else backoff. `SlotRecentRuns`: newest load wins.
- `SlotNotificationPolicy.finished`: caller MUST reset its baseline to nil when `SlotQueue.isLive` goes false (disconnect is not "finished"). `SlotQueue.snapshot` is `.empty` whenever not live.

## Hosts
- Keychain off main (#651): per-connect reads go through `HostRegistry.readHeaders` (`@concurrent`), never `headers(for:)` (sheet init only); `DeviceIdentity` is an actor. Writes stay on main (rolled back with the `hosts.json` save).
- `hosts.json` + `SecretStore`; one `DaemonStore` per host (This Mac first; `local == nil` on iOS: remotes only, `.local` resolves to nil, `clientKind: .ios`). `DeviceIdentity` Noise key (`KeychainSecretStore`) NEVER replaced (unpairs every host).
- iOS storage (#428): `HostStorage.appGroup` = App Group container + keychain access group (data-protection keychain, `ThisDeviceOnly`); missing container throws, never a fallback location. `DeviceIdentity(record:)` writes the key's public half there after storing it; record present (or unreadable) + key missing/different -> `keyMissing`/`keyMismatch`, never mints. `DeviceIdentityError` is permanent (host status `.deviceKeyUnusable`); only the person's `reset()` mints anew. Mac: no record, default keychain.
- Connector pins host key on first use; changed key / denied pairing -> `.blocked` until `retrust`/`reconnect`. 1-4 routes (`urls`, `url` first for older readers); `lastGoodURL` first; a route with another key is skipped, `hostKeyMismatch` only if all failed and a typed route showed it.
- Routes race (`RouteRace`, #428): only the first key-checked route says hello; every other attempt closed with no hello. `HostsLifecycle` (mobile) never starts or reconnects a `.blocked` or `.awaitingPairing` host. Read `docs/internals/client.md` Hosts before changing the race, lifecycle or probes.
- `HostsStore.deviceName` (identity inits only; nil otherwise): sanitized, read once per connector made (existing connectors keep theirs).
- `RouteProbe` (#433) = TCP connect only, never gates a connect. Before the person taps Pair only `RouteKind.probesUnasked` routes are probed (private/Tailscale IP literal, loopback, `.local`, `localhost`; never by name `*.ts.net`: Funnel is public), else `notChecked` (#532: a hostile link's probe leaks the device's IP).
- Invitation token lives ONLY in a `PairingInvitationBox` on the first connector (never `hosts.json`/Keychain/logs). Permanent verdicts (`invitationExpired/Used/Invalid`) -> `.blocked`. A link whose key is a registered host's pin = re-invite (merge routes, cap 4); refused re-invite drops the token and retries with plain handshake.
