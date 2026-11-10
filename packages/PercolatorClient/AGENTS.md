# PercolatorClient

`DaemonClient`, `DaemonStore` (+`TrustCenter`), per-session models, `Hosts/`. Deps: Protocol only. Daemon-side counterparts: `PercolatorCore/.../Remote/AGENTS.md`, `.../Notifications/AGENTS.md`, `.../Browser/AGENTS.md`.

## Invariants

- Ids host-qualified; `HostID` not unique across Macs: anything resolving a host from an id carries a `HostRef`.
- `DaemonClient`: an event may arrive BEFORE the response to the request that caused it; never assume response-first. No task may hold the client across a suspension (terminal input = `TerminalInputQueue`, Mutex). Dropped without `close()` -> `isolated deinit` finishes every stream (`finishStreams`; port tunnels end `.connectionLost`).
- `DaemonStore` is the ONLY mirror of daemon state; it changes only from Welcome or an event. Allowed exceptions (answers that upsert): `refreshRemote`/`configureRemote`/invitation calls, `renameSession`, `clearAgent`/`setAgentSettings`/`updateProjectSetting`, `removeProject`; `createSession`/`forkSession` insert only if the event hasn't arrived. Anything else new: plain request, let the event update the mirror.
- `sidebar`: `adopt` sets it BEFORE `.connected` (Mac drops collapse keys of unknown groups on `.connected`). Every change via `setSidebar`. Client never sorts except `SidebarLayout.effective` (in `SidebarModel`). `SidebarReorder` indexes against the layout with the moved item removed; callers pass raw `store.sidebar`, never `effective`. `applySidebar` calls are sent one at a time.
- `Session.firstPendingRequest` = the ONE current-request rule (row, daemon notification policy, `currentRequestID`, `respondToPending` -> `.notLoaded`/`.stale`/`.sent`).
- `ProviderInfo.effective(_:)` = ONE rule for UI provider info. `ProviderAvailability` reads RAW `DaemonStore.providers`, never `effective`; empty list = no block (no flash). Wording is shared with the Mac loss alert via `ProviderLoss.block`/`explanation`. `ProviderLossTracker`: first non-empty list = baseline; empty ignored; call `forget(host:)` on host removal/store replacement/before a connection's first list. Configured-default sites stay `defaultProvider ?? .claude` on purpose.
- macOS 27 SwiftUI drag: every release inside the workspace runs on the SOURCE strip's `reorderContainer`; the row's/other strips' `dropDestination`s never run. `TabDropRouting.reorderRelease` decides from the live `TabDragState.target`.

## Recipe: new wire request (client side)
1. Method on `DaemonClient` (extension file `DaemonClient+X.swift`; `DaemonClient.swift` is near SwiftLint length limits). Add to `DaemonLink` only if models need a fake; protocol-extension default may throw `unexpectedResponse`.
2. Plain request on `DaemonStore` (`DaemonStore+X.swift`, `send` is internal): `.failure` -> throw the `ProtocolError`, other answer -> `unexpectedResponse`, no link -> `connectionClosed`.
3. State change arrives by event; mirror it in `DaemonStore` event handling and Welcome adoption (`adopt`). New fields optional.
4. Pushed stream: follow type registers the stream BEFORE the subscribe request (a push behind `.accepted` isn't lost; refused -> drop stream), `bufferingNewest(n)`, second follow of one session ends the first, unfollowed pushes ignored, teardown (`finishStreams`) finishes all. Unsubscribe from an unstructured task.

## Recipe: new per-session model (`AgentSession`, `TerminalSession`, `DiffSession`, `FilesSession`, `PortsSession`, `SimulatorSession`, `BrowserTabModel`, `BrowserMediaSession`)
- Shared via a `*Registry(store:)` (`RefCountedSessions`; last release stops + unsubscribes; some have no warm capacity). Registries live in the app's `HostScope`.
- Take `topic: SessionTopic?` and hold it via `TopicHold`: `join()` before each subscribe, `notSubscribed` -> `rejoin()` + backoff, `stop()` -> unsubscribe then `leave()`. Never `sub` by hand. `DaemonStore` topic requests are chained per session (`topicTails`); `followSession` is counted. `joinsTopics: false` for stores on the local socket (This Mac, menu bar helper). `resendTopics` runs before a new link is exposed.
- Run loop shape (`PortsSession`): follow -> phase `loading`/`live`/`reconnecting`/`.unavailable`. Subscribe `notFound`/`invalidRequest` -> `.unavailable`, no retry. Other failure/ended stream -> `.reconnecting` + `Backoff`. Quiet-resubscribe rule: a stream that ended with no batch counts toward `maxQuietResubscribes` (3) before backoff; a batch resets it. Hold the model weakly in the loop.
- Stale answers: generation/sequence counters (`readID`, `attachSeq`, per-folder generation); apply an answer only if still newest.
- `stop()` must never await something a hung request could block (bounded waits, e.g. `attachWaitLimit`, `farewellLimit` 1 s).

## Files (`FilesSession`, `FileTreeModel`)
- `FileTreeModel`: one per Files tab instance. `selection` is a file only (folder/truncation row select = no-op). Truncation note row path is NUL-prefixed, never an entry. Reveal loads expanded children parents-first; a relisted shown folder reveals only children (never re-loads itself: no retry loop). Reads: `ClientError` is never shown (re-read on next `Change`); `readID` drops stale answers. `stop` never cancels spawned tasks (a folder load may be shared). View entry points `choose`/`chooseResult`/`toggleNow` use `Task.immediate`.

## Ports discovery vs tunnel
- Port tunnel (`Ports/`, `DaemonClient+PortTunnel.swift`): `PortStream` one reader + one writer; window `PortWire.window`, chunks <= `PortWire.maxChunk`; inbound unread > window + maxChunk ends `.limit`. TEARDOWN: a reader parked in `next()` ignores cancellation; always `close()` before awaiting a reader task/group. A `PortStream` dropped without `close()` holds one of the daemon's 64 stream slots until the connection ends.
- `PortForwards` (actor, one per remote host; owner `HostScope` MUST `closeAll()`, leases hold the actor weakly): `NWListener` pair `127.0.0.1:P` + `[::1]:P` per remote port, ref-counted leases. Same-port binding only when `settings().sameLocalPort`, port not denied and `>= minSamePort` 1024; else fallback range (Debug 49200-49299, Release default), then any port. Stopped listener replaced on next lease.
- `BrowserURL.loopbackHost` = ONE loopback rule (SECURITY: a host page can hand the tab any link). Judged on `percentEncodedHost`, any `%` refused, only `localhost`, `*.localhost`, dotted-decimal 127/8 IPv4 (no leading zeros), `::1`. Never loosen. `RemoteLoopbackRewrite` changes host+port only; tab/daemon/`BrowserSync` stay in original-URL space (`original`). Known limitation: sub-resources to other loopback ports are not rewritten (`BrowserSamePortWebKitTests`).

## Notifications (#177)
- `follow(notifications:)` ONE stream registered before subscribe; `updateNotifications` keeps the stream (empty kinds unsubscribes). `DaemonStore.syncNotifications` runs after each `adopt` (before the connect-time remote refresh, on purpose) and on filter change, chained so newest filter wins; a filter already sent on this link is not re-sent. `notificationEvents` has exactly ONE long-lived consumer (Mac `NotificationController`): two concurrent iterators crash. Consumer must not retain the store. No client-side policy.

## Browser (#255, #319, #323, #344)
- `DaemonStore` browser requests bracket the tab's session topic per call (counted). A tab client model must hold `SessionTopic` for the tab's lifetime so high-frequency input/geometry add no sub/unsub. `linkGeneration` +1 per adopted link (a new link views no tab).
- `BrowserSync`: load the daemon URL only when it changed, differs from last commit and isn't one of this client's own reports awaiting echo (`unechoed` FIFO <= 8). Title is sent under `daemon.url` (daemon drops a titled update whose URL text differs). Page identity = `BrowserURL.isSamePage`.
- `BrowserTabModel`: geometry one in flight, newest wins, epoch-guarded resends (resends fire only on context changes, never from a resend's own failure). Context change: drop queued input, queue closing edges for gestures already started, re-send focus. Input queue caps 256 (shed oldest motion) / 1024 hard (never shed an edge unless all are edges). Native UI refusal = `.dismiss` for every kind (never `.allow(false)`: DENY sticks to the origin; only the person's Deny).

## Browser site approval (#321, `DaemonStore+BrowserSites.swift`)
- `pendingBrowserApprovals` (arrival order) = `browser.approval` by request id (duplicate ignored) minus `browser.approval.resolved` (unknown id fine). `apply` handles both BEFORE the `seq > lastSeq` guard: the hello replay carries seq == welcome.seq; idempotent. `adopt` resets the list (new link's replay refills).
- `answerBrowserApproval(id, answer)` removes the row at once, restores it at its index on failure, except `notFound` (stays removed); never restores when `linkGeneration` changed or a `resolved` for the id arrived meanwhile (`answeringApprovals`/`resolvedWhileAnswering`).
- `browserSiteGrantList(project:)` returns `persisted` (false = daemon keeps decisions for its run only: UI must say so); `browserSiteGrants`, `revokeBrowserSite`, `clearBrowserSiteData` plain requests. `.browserApproval` notification -> `SessionNotification.Kind.browserApproval` (`title` = site).

## Browser media (#317; daemon side Core `Browser/AGENTS.md`)
- `BrowserMediaSession`: holds the topic from first join to `stop`; `tabGone` is NOT "tab closed" (`tab.dropped` sends it): caller checks the tab. `startTimeout` 5 s; second timeout in a row -> `.startTimedOut`. `stop()` waits for in-flight attaches (<= `attachWaitLimit` 5 s) before ONE detach (daemon runs requests concurrently; a detach could overtake an attach); `BrowserMediaSuccession` stops an old session's late detach ending a newer session's attach.

## Simulator (#289, #290, #348, #351)
- Lane (`SimulatorLane`, actor): `start()` = epoch+1; `config` accepted only for the current epoch; ack = receipt for EVERY frame of the current stream once the sink handled it (incl. decode failures, deltas dropped awaiting keyframe) or the 2-frame credit window deadlocks; NO ack for retired/stale-epoch frames or frames before the accepted config. 3rd consecutive decode failure -> restart (`restartOnDecodeFailure: true`) or `.decodeFailed` (remote views). `finish(reason:)` required to end the inbox pump. Opening on an open id = client-local supersede (daemon never sends `.superseded`); new lane's `firstEpoch` = previous `lastEpoch`+1 so stale acks never credit the new stream.
- `SimulatorSession` keyed `SimulatorKey{session, udid?}`. Attach BEFORE reading states; re-attach when state turns `.booted`; one retry per boot (`retriedThisBoot`). Refusals -> `attachError`, phase stays `.live`. UI keys Recover off `attachError`/`.fused`, never `attachment == nil`. `stop()` waits for attaches (<= `attachWaitLimit` 5 s), then `simulator.detach` on the connection the last attach used (`attachSentOn`), then unfollow, `hold.leave()`. Daemon holds are per (connection, session); two views of one device share one stream id (later wins, other `.elsewhere`).
- `SimulatorInput`: gate `canSendInput` = attachment + `.booted` + worker `.running` + capability `hid`; refused `down` drops the whole gesture; `up` for a sent `down` always goes. `down`/`up` never coalesced; moves merged per 16 ms; batches <= 64; sends serialised. Seq per (connection, session) from 1; `reset()` ONLY when a follow lands on a different connection object, NOT on resubscribe over the same one. `stop()` lifts an open touch before detach.

## Attachments (#130)
- `AttachmentUploads` per agent via registry (not `RefCountedSessions`: uploads outlive tab leases). Holds the session topic while any upload runs. Chunks 1 MiB via `sendUploadFrame` (not the terminal queue); > 512 MiB -> `.failed(.tooLarge)` without a request. Failures: read error -> `.unreadable` (+ `attachment.cancel`), `ProtocolError` -> `.tooLarge`/`.refused`, transport/cancel -> `.connectionLost` (no cancel; daemon drops a cut upload). `cancel`/`begin` run unstructured. File I/O off the main actor, one `FileHandle` per upload closed on every exit.
- `AttachmentPreviews`: LRU 64 entries / 64 MiB, keyed (agent, id); `.missing`/`.tooLarge` cached, `.unavailable` not; `noteStored` drops that agent's `.missing`.
- `ComposerAttachments.tokenRegex` = the one token rule (`[Image #n]`/`[File #n]`); PercolatorUI matches with it. <=20 items; numbers only grow.

## Slots
- `SlotNotificationPolicy.finished`: caller MUST reset its baseline to nil when `SlotQueue.isLive` goes false (disconnect is not "finished"). `SlotQueue.snapshot` is `.empty` whenever not live.

## Hosts
- `hosts.json` + `SecretStore`; one `DaemonStore` per host (This Mac first). `DeviceIdentity` Noise key in `KeychainSecretStore`, created once, NEVER replaced (a new key unpairs every host).
- Connector pins host key on first use; changed key / denied pairing leaves store `.blocked` until `retrust`/`reconnect`. 1-4 routes (`urls`, `url` first for older readers); `lastGoodURL` first; a route with another key is skipped, `hostKeyMismatch` only if all failed and a typed route showed it.
- Invitation token lives ONLY in a `PairingInvitationBox` on the first connector (never `hosts.json`/Keychain/logs). Permanent verdicts (`invitationExpired/Used/Invalid`) -> `.blocked`. A link whose key is a registered host's pin = re-invite (merge routes, cap 4); refused re-invite drops the token and retries with plain handshake.
