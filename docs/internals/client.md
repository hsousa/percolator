# PercolatorClient internals

How-it-works for per-session models and hosts. Invariants: `packages/PercolatorClient/AGENTS.md`.

## File preview (`FilePreviewSession`, #476)

- One per (session, stored path) via `FilePreviewRegistry` (no warm: watches capped 32/connection).
- Follow then read; read again per change inside the loop (the stream's buffer coalesces a burst). `deleted`/`notFound` with content = `isDeleted` over it, without = `failure`.
- Watch refused (non-`internalError`) = `.notLive`, one read, no retry.
- `oversized` = `files.readRange` chunks; a version/total change, overshoot or early empty chunk restarts (`maxChunkRestarts` 3, then `unstableMessage`).
- Reads serialised (`readTail`), nothing stored after `stop`. `fullBytes()` = whole file for Save….
- `DaemonStore.readImageBytes` (#477) = same read (`FileReadSource`) under the session topic, images/PDF only.

## Browser media (#317; daemon side `docs/internals/browser-daemon.md`)

- `BrowserMediaSession` holds the topic from first join to `stop`. `tabGone` is NOT "tab closed" (`tab.dropped` sends it): caller checks the tab.
- `startTimeout` 5 s; second timeout in a row -> `.startTimedOut`.
- `stop()` waits for in-flight attaches (<= `attachWaitLimit` 5 s) before ONE detach (daemon runs requests concurrently; a detach could overtake an attach). `BrowserMediaSuccession` stops an old session's late detach ending a newer session's attach.

## Simulator (#289, #290, #348, #351)

- Lane (`SimulatorLane`, actor): `start()` = epoch+1; `config` accepted only for the current epoch.
- Ack = receipt for EVERY frame of the current stream once the sink handled it (incl. decode failures, deltas dropped awaiting keyframe), or the 2-frame credit window deadlocks. NO ack for retired/stale-epoch frames or frames before the accepted config.
- 3rd consecutive decode failure -> restart (`restartOnDecodeFailure: true`) or `.decodeFailed` (remote views). `finish(reason:)` required to end the inbox pump.
- Opening on an open id = client-local supersede (daemon never sends `.superseded`); new lane's `firstEpoch` = previous `lastEpoch`+1 so stale acks never credit the new stream.
- `SimulatorSession` keyed `SimulatorKey{session, udid?}`. Attach BEFORE reading states; re-attach when state turns `.booted`; one retry per boot (`retriedThisBoot`). Refusals -> `attachError`, phase stays `.live`.
- `stop()` waits for attaches (<= `attachWaitLimit` 5 s), then `simulator.detach` on the connection the last attach used (`attachSentOn`), then unfollow, `hold.leave()`. Daemon holds are per (connection, session); two views of one device share one stream id (later wins, other `.elsewhere`).
- `fullScreenshot(_:chunkBytes:)` (#312): `simulator.screenshot.read` chunks in order on the current connection; `unexpectedResponse` on `size` outside 1...`SimulatorFullCapture.maxSize`, `chunkBytes <= 0`, wrong kind, `total != size`, empty chunk before the end, overshoot, no PNG signature, no udid; `ProtocolError` rethrown; cancellation checked before each chunk.
- `SimulatorInput`: gate `canSendInput` = attachment + `.booted` + worker `.running` + capability `hid`. Refused `down` drops the whole gesture; `up` for a sent `down` always goes. `down`/`up` never coalesced; moves merged per 16 ms; batches <= 64; sends serialised. Seq per (connection, session) from 1; `reset()` ONLY when a follow lands on a different connection object, NOT on resubscribe over the same one. `stop()` lifts an open touch before detach.
- Ownership (#1021): `refreshOwnership` sends `simulator.list` on the current link and keeps the owned udids (`ownedBySession`), re-marking every later state; refusal/failure keeps them, only the newest ask applies. `SimulatorSurface` asks per model, `linkGeneration` and udid list, and again when the picker opens (the run loop never asks).

## Attachments (#130, #271)

- `AttachmentUploads`: chunks 1 MiB via `sendUploadFrame` (not the terminal queue); > 512 MiB -> `.failed(.tooLarge)` without a request. Read error -> `.unreadable` (+ `attachment.cancel`), `ProtocolError` -> `.tooLarge`/`.refused`, transport/cancel -> `.connectionLost` (no cancel; daemon drops a cut upload). `cancel`/`begin` run unstructured. File I/O off main actor, one `FileHandle` per upload closed on every exit.
- `AttachmentPreviews`: LRU 64 entries / 64 MiB, keyed (agent, id); `.missing`/`.tooLarge` cached, `.unavailable` not; `noteStored` drops that agent's `.missing`.
- Image sizes: `start(_:imageSize:)` measures an image at every preset on first run (`images`, off main), sends the preset's bytes; `resize(token,to:)` re-runs from the source (false once forgotten). `runs[token]` generation: a replaced/cancelled run writes nothing but still `leaveIfIdle()` (else the topic leaks). Default = `ImageSizePolicy.effective` (project `attachments.imageSize` over the client's). `Item.imageSize`/`sourceID` persist with the draft; `beginResize`/`endResize` (stale answer ignored, nil restores). `DaemonStore.deriveAttachment` holds the session topic per call.

## Slot timelines (#706)

- `followSlotTimeline(job:)` per job; early deltas held, then only the answer's `followID` kept. `bufferingOldest(512)`: a consumer that far behind loses the stream, never single deltas. `SlotTimeline` (`SlotTimelineRegistry`): snapshot replaces, deltas append (`maxLines` -> `linesSkipped`); weak loop; `stop()` unfollow <= `farewellLimit`; ended -> unfollows, keeps content; `notFound`/`invalidRequest` -> `.unavailable`, else backoff. `SlotRecentRuns`: newest load wins.

## Hosts: connecting

- Routes race (`RouteRace`, #428): next route starts `routeStagger` (300 ms, injected clock) after the previous or at once on a failure; first key-checked route says hello (final), every other attempt cancelled/closed with no hello. Tests about per-route outcomes pass a long stagger (deterministic order).
- `HostsLifecycle` (mobile, #1196): background keeps every connected link (hosts hear `background` via `HostsStore.presence`, awaited before it returns) and stops (parks) every other host but `.blocked` ones; a kept link lost in the background is parked (watched with `Observations`), never redialled there. Foreground: `active`, every kept link `checkLink`ed (dead -> redial at once), parked hosts started (new hello snapshot; a blocked host is never asked again). `holdLink` starts/stops only a parked host. Path (first = baseline, ignored in background): an interface gone -> `reconnect` every remote; back after `.unsatisfied` -> only those not connected. Never a `.blocked` or `.awaitingPairing` host. An added interface changes nothing.
- `RouteKind`/`RouteProbe` (#433): advisory pre-pair reachability = TCP connect only (nothing sent), timeout on an injected clock; never gates a connect.

## Host names (#974)

`RemoteHost.followsHostName` -> `name` tracks `reportedName` (the link's `n=`, then `HostSettings.name` via `DaemonStore.hostNameReported`), cleaned, numbered (`name 2`) while another host or "This Mac" has it (`HostRegistry.unused`); an empty report is ignored.
- A link name left as offered (or none) follows; another one is typed and stays. Edit Host: another name stops following, an emptied one (`update(followHostName:)`) resumes.
- Entries saved before #974 (no `followsHostName`) follow only if named like a route host or a dotted spaceless name, with or without a trailing number.
- A link too long for the name omits `n=`; the welcome brings it.

## Protocol window (ADR 0036, `DaemonStore+ProtocolWindow.swift`)

- `DaemonClient.peerProtocol` = the welcome's `protocolVersion`; `request` refuses a method whose `ProtocolFeature.since` is above it with a local `unsupported` `ProtocolError` (never sent). UI hides such features via `DaemonStore.supports(method:)` (true while not connected).
- Hook store (the Mac app's This Mac store) connected to an older daemon inside the window: used at once; `restartOlderDaemonWhenIdle` sends ONE `daemon.shutdown{restart, whenIdle}` per link, only while no unarchived session has a running terminal (re-checked on every `applySessions`). Never a newer daemon, a remote host or the menu bar helper (no hook). Below the floor: the mismatch path (drain prompt, replace policy) as before.
- Refusal side: `MismatchInfo.outdated(app:)` (`.this` = this app, `.peer` or no details = host) -> `RemoteHostStatus.appOutdated` / `.versionMismatch` (`RemoteConnector.mismatchStatus`, `HostsStore.status`). Both keep retrying.

## Browser tab model (#255, #319, #323, #344, #417, #418)

- `BrowserTabModel`: geometry one in flight, newest wins, epoch-guarded resends (resends fire only on context changes, never from a resend's own failure). Context change: drop queued input, queue closing edges for gestures already started, re-send focus. Input queue caps 256 (shed oldest motion) / 1024 hard (never shed an edge unless all are edges). 
- Inspector (#417): `BrowserTabKey.surface` (`.page` default) = one model per surface. `.inspector` model: context from `tab.inspector?.contextID`; geometry/input (closing edges too)/viewer attach carry `surface: .inspector` (`wireSurface`; page sends nil); never presents native UI. `browserViewerEvents(for:surface:)` delivers only that surface's events (nil = page). `open|closeBrowserInspector` plain requests. `BrowserMediaSession` over an `.inspector` key (#418) sends `surface: .inspector` on attach/detach/remote input (page: nil); `setSurfaceSize` = inspector pane `browser.geometry` while streaming, one in flight, newest wins, again per lane (page: no-op, never resized remotely).

## Tab drag (macOS 27 SwiftUI)

- macOS 27 SwiftUI tab drag: a release runs on the SOURCE strip's `reorderContainer` (`TabDropRouting.reorderRelease`, live `TabDragState.target`) or on another strip's `dropDestination` (drag state usually cleared: slot from the drop location; SwiftUI's `reorderDestination` is nil across strips). The latch keeps it one batch.

## Browser site approval (#321, `DaemonStore+BrowserSites.swift`)
- `pendingBrowserApprovals` (arrival order) = `browser.approval` by request id (duplicate ignored) minus `browser.approval.resolved` (unknown id fine). `apply` handles both BEFORE the `seq > lastSeq` guard: the hello replay carries seq == welcome.seq; idempotent. `adopt` resets the list (new link's replay refills).
- `answerBrowserApproval(id, answer)` removes the row at once, restores it at its index on failure, except `notFound` (stays removed); never restores when `linkGeneration` changed or a `resolved` for the id arrived meanwhile (`answeringApprovals`/`resolvedWhileAnswering`).
- `browserSiteGrantList(project:)` returns `persisted` (false = daemon keeps decisions for its run only: UI must say so); `browserSiteGrants`, `revokeBrowserSite`, `clearBrowserSiteData` plain requests. `.browserApproval` notification -> `SessionNotification.Kind.browserApproval` (`title` = site).

## Demo host (#485)
- `DemoConnector` (`PercolatorDemo`) makes a fresh `DemoDaemon` + `DemoTransport` per connect and runs the real `DaemonClient.connect(transport:)`: events, agent streams and terminal data frames are the real wire's, so `DaemonStore.client` (agent/terminal sessions) works; wrapping the link in another `DaemonLink` type would break them. The client closing the transport stops the daemon.
- State (#1183) = the shared demo world `fixtures/demo-world.json`, bundled as a byte copy `PercolatorDemo/Resources/demo-world.json` (`DemoWorldTests` fails on drift: edit the fixture, copy it). `DemoWorld` decodes only groups, projects, sessions, terminal (hosts, slot jobs, diff, simulator, browser stay Mac-scene only). `DemoFixtures`: ids = `slug(name)`; groups -> `Snapshot.sidebar` groups + session order; tint -> `settings` user tint; `parent` -> `parentID`; a `steps` turn = mid-turn (steps before the last `Bash` done, that one running, no reply); `reply` alone = done, unread per `unread`; `approval`/`question` = waiting with that request (`request-<slug>`, summary detail by the daemon's `PendingRequestSummary.make` rule: description first); a turn-less session = idle, empty transcript; `terminal.lines` = scrollback (`$ ` lines get a prompt). `agent.respond` allow -> tool result + `aftermath` text + turn end after `DemoDaemon.replyDelay`; answers -> `answered` + the chosen label; deny -> text; a decision that doesn't fit (allow on a question, answers on an approval) -> `invalidRequest`; a turn ending by reply first lands the open step's world result; `agent.interrupt` on a running turn ends it now (open step `Interrupted.`, `error_during_execution`), else no-op; a newer canned reply replaces an older one (one per agent); `agent.prompt` -> canned reply; `session.markSeen`/`session.visible` clear `unread` (a turn ending while shown stays seen); terminal = canned scrollback, typed input echoes one canned line. Answered harmlessly: `notifications.subscribe`, `device.list`, `remote.status`, `sidebar.apply` (the unchanged layout), `terminal.resize`. Everything else: `DemoRefusal` (`invalidRequest` + fixed English message the daemon sends; `ErrorMessage` shows the localized text; the iOS shell's alert offers pairing).
- `HostsStore.startDemo`: a `HostConnection` (ref `demoRef`, `remote` nil, `isDemo`) appended to `remotes`; no registry/keychain writes. `endDemoIfPaired()` (the shell calls it when a non-demo host connects, never at `addHost`: a cancelled pairing leaves the demo up) ends it. The shell also keeps the demo from the first-host push prompt. `agent.prompt` is always accepted (a pending approval stays; one canned reply per agent at a time); the refusal text is `ErrorMessage.demoRefusalText` (localized, host wording). A background/foreground cycle reconnects = a fresh daemon (state resets). Tests: `DemoDaemonTests`, `DemoWorldTests`, `HostsStoreDemoTests`, iOS `DemoUITests`.

## Editor (#1169, ADR 0038; `EditorSession`, `DaemonClient+Editor.swift`)

- One-server OT client: `text` = `confirmedText` (daemon's at `confirmedRevision`) + `inFlight` (at most one `editor.edit`) + `queued`. A local op applies at once and appends to `queued`; `flush` sends `queued` when nothing is in flight, the phase is `open` and the buffer is editable. Queued ops that `validate` refuses against `confirmedText` (a transform landed inside a `\r\n`) go as `diff(confirmedText, text)` instead; past `maxQueuedOps` (256) they collapse into one diff.
- Ack = this hold's own `editor.ops` push (`author` == `EditorBuffer.author`), never the answer: the answer only records the in-flight edit's fate (`applied`), and only its own edit's (`editSequence`: an acknowledged edit's late answer never marks the next one). A foreign push transforms against `inFlight` then `queued` (`TextOT.transform`, this hold's author vs the push's, as the daemon does), applies to `text`, carries both undo stacks and reaches observers as `.remote`.
- Dropped: another epoch, a revision <= confirmed (a replaced hold's copy). Reopened: a revision gap, an own push with nothing in flight, a transform that throws, a refused edit (`ProtocolError`), a `closed` state / ended stream. Pushes are ignored from the reopen request on (`reopenRequested`); the run loop awaits the in-flight edit's answer first (its fate decides the merge).
- Merge on every reopen after the first load (same or new epoch): ancestor = the last text both shared (`confirmedText`, plus the in-flight edit when its answer came back; unknown fate after a lost connection: whichever of the two `diff`s nearer the fresh text). `diff(ancestor, local)` is transformed against `diff(ancestor, fresh)` (fresh by `TextAuthor.disk`) and queued as one edit (`resending`); observers get `diff(local, merged)` as `.rebased`. A resend refused again drops the local edits (`droppedEdits`, text back to the daemon's): never a loop.
- Read-only (`editor.state` / open answer): `edit`, `undo`, `redo` refused; queued edits wait and go once editable. Typing goes on while `reconnecting` (merged at the reopen). Open refusals: `unsupported` -> `.unsupported`, `notSubscribed` -> rejoin + backoff, other non-internal -> `.failed` before the first load; after it every refusal retries with backoff (`notFound` shows it read-only `deleted`, unsent edits kept), connection errors -> backoff; a stream that ended with no push counts toward `maxQuietReopens` (3) before backoff.
- Undo: each step = ops undoing it against the current `text`; every later op (own via the hold's author both sides, foreign/rebase by theirs) carries the steps; a step that can't be carried is dropped. `coalescing` prepends the new inverse to the last step (not carried through that edit). A new edit clears redo; undo/redo don't. <= `maxUndoDepth` 500.
- `stop`: waits (<= `farewellLimit` 1 s, injected clock) for pending edits to land, ends the run loop (its wait for a replaced hold's edit answer is cancellable: a hung edit never holds it), closes the buffer from an unstructured task (bounded: the close answer waits for the daemon's flush), leaves the topic.
- `DaemonClient`: a cancelled open's late answer closes the hold only when no newer open of the session is pending or answered for that buffer (it would end that one); `openEditor` cancelled before sending registers nothing.
- Save a Copy (#1175): `canSaveCopy` (held, read-only `noWritePermission`/`outsideWorkspace`) gates the UI only; `saveCopy(to:replace:)` needs just a live hold (the daemon takes any editability). `EditorSource.saveEditorCopy` defaults to `unsupported` (test doubles, older links).
