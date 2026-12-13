# Protocol notes (moved out of AGENTS.md)

## Image sizes

- Image sizes (82, #271, `ImageSizing.swift`): `ImageSizePreset` original/large 2048/medium 1568/small 1024 (long edge, never upscaled; unknown value -> `original`; `standard` = large). `ImageResizer` = THE resize rule for client and daemon (stills only; PNG->PNG, JPEG->JPEG q0.85, else alpha ? PNG : JPEG; orientation applied, metadata kept; within edge -> nil = send as is). `attachment.derive{agentID,id,imageSize}` -> `.attachment`; `SimulatorScreenshotParams.imageSize` -> answer `attachmentSource` (full capture); project key `attachments.imageSize`. Pinned `ImageSizeWireTests`.

## Remote browser media and input

- Remote media (`BrowserMedia.swift`, `BrowserRemoteInput.swift`): `maxPixels` 4096...4096*2304, `maxFps` 1...60; `BrowserMediaEndReason` unknown -> `.stopped`. `BrowserInputParams.remote` omitted when nil (v73 payloads stay byte-identical); remote connections send `remote` only. Positions are fractions 0...1; `modifiers` order shift 1, control 2, option 4, command 8 (`maxModifiers` 15 = host `kMaxRemoteMods`; the local `BrowserHostInput.modsMask` is 31, +Caps Lock 16); `validated()` clamps positions and wheel (+-10) and refuses non-finite, long strings (key.text <= `maxCharsBytes`), control chars, and commands not a unique list of <= `maxCommands` 8 from `allowedCommands` (= host `kRemoteCommands`, checked by `hostAllowlistMatches`); a `modifierKeys` code (#545, = host `IsRemoteModifier`) must be exactly its key (name, no text/commands, not `char`). `copy`/`cut` answer `.browserSelection` (<= 1 MiB).

## Disk

- `disk.lowSpace` event (106, #803): `DiskLowSpace{volumePath, freeBytes, thresholdBytes, freedBytes, trashedSlots, stillLow}`, all required; one-shot, no state, no `NotificationKind` (no session); tools never get it. `DiskLowSpaceWireTests`.
- Low-space state (113, #806): `Snapshot.lowSpaceVolumes` + event `disk.lowSpaceState{volumes}` (`DiskLowVolume{volumePath, freeBytes, thresholdBytes}`, all required), full replacement; lossy (bad entry dropped, non-list -> empty), omitted when empty; tools get neither. `DiskLowSpaceStateWireTests`.
- Disk usage/reclaim (109, #804, ADR 0017): `disk.usage{projectID, refresh?}` -> `diskUsage`, `disk.reclaim{projectID, dryRun, items?}` -> `diskReclaim`, event `disk.usageProgress{projectID, done, total}`; tools only session-scoped (111). Answers' `checkouts`/`volumes`/`entries` lossy (bad entry dropped); `DiskCheckoutUsage.slot` unknown -> nil; an unknown `DiskReclaimKind` fails the request. `DiskWireTests`.
- Session-scoped disk (111, #810, ADR 0018): `DiskUsageParams.sessionID`/`DiskReclaimParams.sessionID` (strict: malformed fails the request, never reads as the whole project); answers `DiskVolumeUsage.lowSpaceBytes` (nil = monitor off), `DiskCheckoutUsage.disposablePaths`, `DiskReclaimEntry.paths` (checkout-relative, <= `DiskReclaimEntry.maxPaths` 100), malformed -> nil. `DiskSessionWireTests`.
- Terminal mirror memory (197, #1385, ADR 0049): `DiskCheckoutUsage.terminalMemoryBytes` = the resident bytes of the daemon's terminal mirrors for the checkout's sessions (omitted when none; malformed -> nil). `TerminalThemeWireTests`.
- VM images (149, #1044): `DiskUsage.vmImages` (`DiskVMImage{build, name, sizeBytes, current?}`, lossy, non-list nil), reclaim kind `vmImage` + `DiskReclaimItem.build`, `DiskCheckoutUsage.vmResultsNotIgnored` (malformed nil). `DiskVMImageWireTests`.

## Window (ADR 0036)

- Peers connect when each `current` >= the other's `minimumPeer` (`ProtocolWindow`, THE rule: daemon `VersionGate`, `DaemonClient`, `RemoteConnector`). A peer that sends no floor (< 163) is exact match. `minimumPeer` frozen at 171 for the first public release (#1166): a literal, never `current` (the release script refuses that); raising it is deliberate (90-day rule, release script).
- Inside `minimumPeer...current` the pinned surface only grows (`ProtocolWindowGuardTests` over the `WireSurfaceTests` tables): a new request method needs a `ProtocolFeature(method:since:)` entry (clients gate on it, `DaemonClient` refuses locally with `unsupported`); a removal, a field made required or a renamed raw value keeps a shim (old request answered, old field sent) until the floor passes it.
- `ProtocolFloorGoldenTests`: request envelopes + minimal `Hello`/`Welcome` frozen per floor must keep decoding; freeze a set (`WireSurfaceTests.allRequests()`, one envelope per line) whenever `minimumPeer` moves (the floor always has its set, `aFrozenFloorHasItsGoldens`); drop a set once the floor passes it.
- Unknown request method -> daemon answers `unsupported` (`UnknownRequestMethod`), malformed known one -> `invalidRequest`.
- The daemon filters an event or field for an older peer only where that peer would act wrongly (explicit `since` check at the send); otherwise it relies on client tolerance (undecodable events/envelopes skipped, unknown fields ignored).

## Browser viewer

- `browser.viewer` event (`cursor|caret|keyUnhandled|status`), native UI (`menu|fileChooser|permission|nativeCancelled`) (176, #1228: `BrowserMenuItem.copy` = text the viewer copies to its own pasteboard when the item is chosen, then answers its index; malformed/empty nil, context menus only), `browser.viewer.attach`, `browser.native.answer`: local non-tool only.
- Hand-written coding `{kind, <kind>: payload}`: unknown kind / missing payload fails decode.
- `BrowserNativeAnswer` exactly one of `index` (-1 dismissed)/`paths`/`allow` (person's choice; `false` = Chromium DENY remembered per origin)/`dismiss` (must be true; every automatic refusal, page may ask again).
- `BrowserGeometryParams.x/y` both or neither, |v| <= 1e6.

## Diff

- `diff.blob` (165, #1153, `Diff.swift`): `{sessionID, path, side: base|current, sizeOnly?}` -> `diffBlob{size, data?}`; params strict; data nil over `DiffBlob.maxBytes` (= `AttachmentLimits.maxReadBytes`) or `sizeOnly`, malformed data decodes nil; missing side = `notFound`. Session-scoped (remote topic), tools denied. `DiffBlobWireTests`.
- Diff scopes (166, #1154, `Diff.swift`): `diff.subscribe|unsubscribe` take `DiffSubscribeParams{sessionID, scope?}` (nil = `session`, same JSON as `SessionTarget`), `DiffSummary.scope` (nil = session) routes pushes per scope; `commits` (newest first, <= `DiffCommit.maxListed` 50, bad entries dropped) + `commitsTruncated` (only true); `diff.commit{sessionID, sha}` -> `diffSummary` with `commit`; `diff.file|blob` `scope?`/`commit?` (both = decode fails). A sha on the wire = `DiffCommit.isValidSHA` (40/64 lowercase hex), strict in requests, nil in models (`Session.startHead`). `DiffTarget` = the Swift-side pair. Session-scoped (remote topic), `diff.commit` tools denied. `DiffScopeWireTests`.

## Stream-id classes

Stream-id classes (top bits): reserved `0x8000_0000` (`TerminalData.reservedStreamFlag`/`isReservedStream`; no feature uses it: daemon refuses `terminal.subscribe` for such an id, both peers drop its data frames); simulator/browser video `0x4000_0000` (mask `0xC000_0000`, `isVideoStream` = top two bits `01`).

## Accepted WebSocket caps (#525)

Accepted `WebSocketTransport` caps (#525, `HandshakeGatedTransport`): 1025 B until the handshake completes, then `maxUnadmittedMessageSize` (one sealed 64 KiB payload) + `maxUnadmittedBufferedBytes` 256 KiB unread (WS and `SecureTransport` streams, `UnreadBytes`) until `SecureTransport.admit()`; dialled transports never capped. Only the daemon gate calls `admit()`.

## Loopback dials (#789)

Every `NWConnection` to a 127/8 or `::1` literal (prod and tests) pins its local endpoint: `LoopbackSource.tcpParameters(forHost:)`/`pin`, WS `WebSocketTransport.dialParameters`. Unpinned, Network.framework fails them `EADDRINUSE` after heavy machine-wide loopback churn (parallel lanes), before binding; retrying the same listener fails too. `localhost` stays unpinned (either family). The `LoopbackSourceTests` guard scans the repo.

## Text OT (#1167, ADR 0038)

- `apply` refuses out of bounds and split surrogates; `validate` also a split `\r\n`. `transform` refuses fields > `maxUnits`, out-of-order edits > `maxUnorderedOps`; one author id per writer. Undo = `invert`, then `transform` through each later edit with its author.
- Inside, each edit composes into one retain/insert/delete component op over the base text (canonical: runs merged, insert before an adjacent delete, no trailing retain; past its end an op retains the rest), the two are transformed with the one-server rule, then turned back into left-to-right replace ops.
- Why `apply` allows a CRLF split: base `"\rX\n"`, B deletes `X`, A inserts `Y` before `\n`; A' lands between `\r` and `\n` of B's result, and both orders still give `"\rY\n"`. Surrogate pairs can't split that way (ops only add/remove whole scalars), so `apply` refuses those.
- Ties: inserts at one offset order by author (UTF-8 bytes), then by inserted text (UTF-16 units), so equal authors still converge; an insert inside the other edit's deleted range survives (the delete splits around it).
- `diff`: lines (split after `\n`) by Myers with common prefix/suffix trimmed, then each changed run of lines by grapheme clusters compared by exact UTF-16 units (canonically equal clusters still differ). Edit budget `min(1000, max(16, 20M / (n + m)))` bounds time and the D^2 trace; past it the run is replaced whole, still exact.

## Editor (167, #1168, ADR 0038)

- `editor.open{sessionID, path, unlock?}` -> `editorOpened{editable, reason?, buffer?}`; no `buffer` = never held (too large, binary, not UTF-8): the client keeps a read-only preview. `buffer.text` has every line ending as on disk, BOM stripped (`bom`); `lineEnding` = the file's most common one, which the client inserts for new lines (the daemon never rewrites ops). `author` = this holder's id (daemon-assigned, never from the client). `unlock` (only `true` sent, malformed fails the request) = the person's "Edit anyway" for an outside file, for every holder.
- `editor.edit{bufferID, epoch, baseRevision, ops}` -> `editorEdited{revision}`. The edit's own `editor.ops` push may arrive before or after its answer; a holder sees every revision once, in order. `notFound`: unknown buffer, other epoch, not held by this connection, or base older than the daemon's kept history: reopen and rebase. `invalidRequest`: read-only, bad ops, base ahead, text past `EditorLimits.maxBytes`.
- `editor.state` = editability change, or `closed: true` (session ended, daemon stopping, holder fell behind): reopen. `editor.close` -> `.accepted` once the last holder's flush landed.
- `editor.saved{revision, failure?}` (169, #1204): rides the holder's stream after the ops it covers, when the outcome changes; `revision` = newest on disk, `failure` = daemon-worded reason of the last failed write (<= 256 B cut at a character, empty -> nil), cleared by a landed write. `EditorBuffer.savedRevision|saveFailure` = the same at open; missing/malformed/negative -> nil = a daemon that doesn't report: the client derives the strip itself.
- `editor.saveCopy{sessionID, bufferID, path, replace?}` (170, #1175) -> `.accepted`: the connection's held buffer (any editability) written to a NEW workspace-relative file; taken name `fileExists` until resent with `replace` (only `true` sent, malformed fails the request).
- Selections (171, #1174): `editor.select{bufferID, epoch, revision, location, length}` (strict: negative or > `TextOT.maxUnits` fails) -> `.accepted`; the client sends it only with no local edit pending, so its offsets are the buffer's at `revision`; the daemon carries it with `TextOT.map` (a position at an op's offset stays before inserted text, one inside a replaced range lands after the replacement). `editor.selection{sessionID}` -> `editorSelections` (lossy list, newest first, `current` on the first). `LayoutRevealParams.selection` (`EditorLineRange`, strict) = the set side: one-shot UI, preview tabs only. `EditorLineRange`: lines and columns 1-based, columns in UTF-16 units, breaks `\n`/`\r\n`/`\r`; no column = whole lines; clamps; a column inside a surrogate pair moves to its start.
- Tolerant: unknown `reason` -> `.unknown`, unknown `lineEnding` -> `.lf`, malformed `bom`/`closed`/`reason` -> nil.

## Slot timelines

Slot timelines (99, #706, ADR 0013; `SlotTimeline.swift`): wire copies of `Slots` timeline records (Protocol can't import Slots); event `kind`/`result`/`output` open strings. Only ids, `followID`, `at` required; wrong-typed optional -> nil, bad list entry dropped. `followID` (daemon, per follow) on snapshot + every `slots.timeline` delta: clients keep only their answer's. `SlotTimelineWireTests`.

## Transport / limits (full notes)

- Noise (`Noise/`): `Noise_XX_25519_ChaChaPoly_SHA256` via `FrameTransport` decorator on remote connections only, never the local socket. Invited variant `XXpsk0` (#176) has no external vector: fixed-ephemeral regression vector generated from this impl.
- Per-source limits (`WebSocketListener` upgrades, Core `ConnectionLimiter`) key by `PeerAddress.rateKey` (IPv6 /64, IPv4 + mapped by address, zone ignored, else raw), never the raw address (#523, ADR 0007).
- Local socket (#1033): `SocketTransport` (POSIX) both ends; never `NWConnection`: it failed `ENETDOWN` under load.
- Liveness (#842): `FrameTransport.checkAlive()` = forced 5 s check; details `docs/internals/link-liveness.md`.
- Loopback dials (#789): every `NWConnection` to a 127/8 or `::1` literal pins its local endpoint (`LoopbackSource`, `WebSocketTransport.dialParameters`), else `EADDRINUSE` under churn.
- `FrameTransport.maxPayloadLength` default `FrameCodec.maxFrameLength - 1`; `SecureTransport` lower. `DaemonServer.send` swaps an `internalError` for any response over `min(16 MiB, maxPayloadLength)`; assumes every transport's limit >= that envelope.
- `PromptQueue`: `maxItems` 20, `maxTotalTextBytes` 1 MiB (past either -> `invalidRequest`); decode drops items past limits or id > `maxIDBytes`; `maxEncodedBytes` ~7 MiB (incl. attachments) keeps queue + 4 MiB conversation page (snapshot 1 MiB) under the 16 MiB frame.
- Attachments (#130): `AttachmentID` = 64 lowercase hex SHA-256 (else decode fails); `UploadChunk` = `FrameKind.upload` (2), client->daemon only; `AttachmentLimits.maxReadBytes` 8 MiB (base64 answer fits a frame). Requests strict; `UserMessage`/`QueuedPrompt` attachments lossy (bad entries, number <= 0, duplicates dropped; > `maxPerPrompt` cut). `PromptAttachment.info` daemon-filled, ignored on `agent.prompt`.
- Pending attachments (120, #907, ADR 0021): `AttachmentBeginParams.projectID`, `SessionCreateParams.agentID|attachments` (strict decode), `attachment.movePending|discardPending` -> `.accepted`, person-only (tools denied). `PendingAttachmentWireTests`.

## Dates

`PercolatorJSON` encodes `Date` as ISO 8601 with ms fraction (wire + `StateStore`); decode accepts fractional then whole-second. Encoding drops sub-ms precision: never compare live model to decoded copy for change detection unless cut by `PercolatorJSON.wirePrecision` (`StateStore.insert` cuts `Session.createdAt`). Tie-break same-instant records by id. Pinned `WireSurfaceTests.dateEncodings`.

## Feature wire notes (full per-feature list; AGENTS.md keeps only the invariants)

- `DeviceName` (#533) = THE cleaner for every name/title from elsewhere (`sanitized`/`cleaned`; validators refusing instead use `isClean`, e.g. `HostRegistry`): strips Cc/Cf/Zl/Zp (U+200D kept only inside an emoji ZWJ sequence), marks > 4 per character; cut 100 characters and 400 UTF-8 bytes. `DeviceNameTests`.
- `AgentNoticeLevel`: unknown string -> `.info`; non-string fails the enclosing `AgentEvent`/`ConversationItem` into `.unrecognized`.
- Tool activity (97, #586): `AgentEvent.toolActivity(ToolActivity)` = an update (nil field keeps, `checkingPermission` false ends the check) folded into `Conversation.toolActivity` (omitted while empty; malformed map -> empty, malformed/negative field -> nil). Entry dropped on its `toolResult` (later reports ignored), all on turn end/exit/clear; <= `maxToolActivity` 64. Live state: never an item, never persisted. `ToolActivityWireTests`. `compaction` (128, #910, `CompactionActivity`) likewise (`CompactionActivityWireTests`).
- `session.fork`: `ProviderInfo.fork` missing = false; error `forkPointNotFound`.
- Provider recovery (85, #457): `providers.check` (no params) -> `.providers([ProviderInfo])`; `agent.setProvider{agentID, provider, clearConversation?}` (false omitted) -> `.agent`, error `conversationStarted`. `ProviderInfo.unavailableKind` (unknown/non-string -> nil) + `searchedPath` (malformed -> nil); `HostSettings.binaryPaths` (`[ProviderID: String]`, malformed -> nil). Pinned `ProviderRecoveryWireTests`.
- Notifications: `notifications.subscribe` replaces the connection's subscription (empty kinds = off); unknown `kinds` dropped. `NotificationKind.terminal` `title`/`body` = daemon-sanitized terminal text (OSC 9/777), the only content on that wire. `Session.firstPendingRequest`/`activeLimit(at:)` shared by `NotificationPolicy` and client.
- `client.activity` (161, #1127, `ClientActivity.swift`): `state` required (unknown fails the request), `idleSeconds` (relative: never a client clock)/`notificationsAllowed` malformed -> nil; `.accepted`. 168 (#1196): `background` = an iOS app's kept link. `PushAwayRules` = THE away settings rule (default, range, clamp) for daemon and clients. `ClientActivityWireTests`.
- Sidebar: `SidebarEntry` hand-coded with explicit `kind`; `SidebarLayout` decodes lossy, unknown sorts read `manual`; `SidebarOp` synthesized enum coding pinned by golden JSON (case/label rename = wire break).
- Host settings: `HostSettingValue` is an object with exactly one of `bool/int/string/strings/unset` (`unset` must be `true`). Key allowlist enforced by the daemon (Core `Config/AGENTS.md`). `Snapshot.hostSettings` malformed -> nil, never fails welcome. Pool budgets are not in it.

- Slot timelines (99, #706, ADR 0013; `SlotTimeline.swift`): read `docs/internals/protocol.md` Slot timelines before changing them. `SlotTimelineWireTests`.
- No project home (118, #893, ADR 0020): `Project.homeSessionID` gone (an older one decodes, ignored); `Surface.home` gone: `{"kind":"home"}` decodes `.unknown` (`Surface.isRetiredHome`, `SessionLayout.droppingRetiredHome()`); `AgentSetProviderParams.clearConversation` kept on the wire, ignored. `ProjectHomeWireTests`.
- `session.removed` (100, #667): `SessionRemoved{sessionID, projectID}`, both required; only for a `.creating` session whose checkout failed (sessions otherwise end archived). Clients drop the session. `SessionRemovedWireTests`.
- `session.visible` (102, #728): `SessionVisibleParams{sessionIDs}` (required) -> `.accepted`; replaces the connection's set (empty = none). No topic gate (orders git work only), tools denied. `SessionVisibleWireTests`.
- Worktree pool (103, #750): `project.emptyWorktreePool` (`ProjectTarget`) -> `worktreePool` (`WorktreePoolCounts{free, held}`, both required, >= 0); `Project.worktreePool` live (malformed nil; omitted under `persistsLegacyProjectSettings`). `ProjectSettingValue` decodes string, bool, int, `[String]`, icon in that order; `ProjectUserSettings` ignores pool keys. `WorktreePoolWireTests`.
- Memory-gate hold (104, #696): `SlotJob.memoryWait` (`SlotMemoryPressure` warn|critical; unknown string -> `.warn`, wrong type -> nil) on a waiting job only the xcslot memory gate holds. `SlotsWireTests`.
- Build-folder hold (105, #815): `SlotJob.folderWait` (`SlotFolderWait{folder, holderID}`, both required, malformed -> nil) on a waiting job whose folder is held; `holderID` = holding job's id (running or ahead), else `outside:<pid>` (#1009). `SlotsWireTests`.
- Job's tool call (156, #1101): `SlotJob.toolUseID` (malformed/empty -> nil, omitted when nil) = the agent call whose shell started it (Core `Slots/AGENTS.md`); nil -> clients keep the newest-running-command fallback. `SlotsWireTests`.
- Outside every agent (157, #1110): `SlotJob.outsideAgents` (only `true` kept, else nil, omitted) = the daemon read the job's whole pid chain and no live agent process is in it (a terminal's job); clients put it on no call. `SlotsWireTests`.
- Disk (`disk.usage`/`disk.reclaim`/`disk.lowSpace*`, VM images): only a session-scoped request is a tool's (`sessionID` strict: malformed never reads as the whole project). Read `docs/internals/protocol.md` Disk before changing a disk message or field.
- Host agent defaults (107, #668): `HostSettings.agentDefaults|cliDefaults` (`[ProviderID: AgentSettings]`), `legacyAgentDefaults` (`AgentSettings`), all optional, malformed -> nil; keys `HostSettingKey.agentDefault(provider, field)`. `AgentSettings.isDangerous(mode:for:)` = THE unattended-mode rule (provider's `dangerous` + Claude `bypassPermissions`). `HostSettingsWireTests`.
- `TurnResult.hitLimit` (155, #1079): only `true` kept (anything else nil, omitted); set by the provider, persisted with the result. `TurnResultLimitWireTests`.
- `AgentNotice.toolUseID` (108, #812): a notice about one tool call (Claude auto-mode denial); malformed/empty -> nil, omitted when nil. UI shows it on that tool's row, else as a notice row. `PermissionDenialWireTests`.
- `usage.refresh` (110, #826): `AccountTarget{accountID}` = a usage key (account or System id) -> `.accepted` at once; figures on the `usage` event; daemon may skip (fresh/in flight/backoff), unknown key no error. Tools denied. `AccountUsage.modelWeeklyUpdatedAt` (nil/malformed -> `updatedAt`, `modelWeeklyRecordedAt`). `UsageRefreshWireTests`.
- Slash command usage (112, #824, `SlashCommandUsage.swift`): `slashCommands.used{provider, name}` -> `.accepted`; event `slashCommandUsage{provider, usage}` replaces that provider's map; `Snapshot.slashCommandUsage` omitted when empty. `SlashCommandUse{score, at}` = decayed run count (`halfLife` 14 d, `recorded` = THE increment, `score(at:)` = THE decay, both sides); negative/non-finite score fails it; maps lossy (bad entry or a name `SlashCommandList` wouldn't keep drops itself, non-map -> empty). Tools denied. `SlashCommandUsageWireTests`.
- Compaction/resume settings (121 #911, 125 #912): `ProjectSettingKey` `agent.autoCompactAfter|idleCompaction|autoResumeOnLimit` (git only), `HostSettingKey` the same, `HostSettings` fields optional (malformed -> nil); `AutoCompactRules` = THE range/default rule for daemon and clients.
- `session.report` (122, #698): `Session.outcome` optional, malformed -> nil; summary <= `SessionOutcome.maxSummaryLength`. 159 (#1120): state `handoff`, `NotificationKind.reportedHandoff`, `confirm` (only true kept, malformed nil), error `reportUnconfirmed`. `SessionReportWireTests`.
- History search (148, #870, `HistorySearch.swift`): `history.search{query<=256, projectID?|sessionID?|agentID?, limit?, cursor?}` -> `historySearch{hits, nextCursor?}`; params strict (a malformed scope fails, never widens), more than one scope refused by the daemon; hits lossy, unknown role -> `.unknown`; 164: hit names + `history.read` (one conversation by ordinal). Tools: ADR 0037. `HistorySearchWireTests`, `HistoryReadWireTests`.
- Diff (165 #1153, 166 #1154, `Diff.swift`): session-scoped (remote topic), `diff.blob|commit` tools denied; wire commit id = `DiffCommit.isValidSHA`. Read `docs/internals/protocol.md` Diff before changing a diff message. `DiffBlobWireTests`, `DiffScopeWireTests`.
- `agent.compact` (119, #905, `AgentCompact.swift`): `{agentID, focus?<=2000, minTokens?}` -> `AgentCompactResult{queued, contextTokens?, skipped?(small|alreadyQueued)}`; compaction is a visible turn queued behind the running one. Malformed optionals -> nil, missing `agentID`/`queued` fails. Pinned `AgentCompactWireTests`.
- `agent.context` (101, #630): `AgentContext{sessionID, agentID, context}`, all required; the daemon sends it instead of `session.upserted` for a context-only change. Clients read `DaemonStore.context(ofAgent:)`; a session's stored `Agent.context` lags until its next upsert. `AgentContextWireTests`.
- Editor (ADR 0038; OT #1167 `TextOT.swift`, wire 167 #1168 `Editor.swift`): `TextOT` = THE transform, daemon and clients; `validate` only on person-authored ops. `editor.*` session-scoped (remote topic), tools denied but `editor.selection` (171, #1174); 170 (#1175): `saveCopy` -> `.accepted`, `fileExists`; `notFound` = reopen. Read `docs/internals/protocol.md` Text OT + Editor before changing either. `TextOTTests`, `EditorWireTests`.
- `Perf` (#626): signpost subsystem/categories/names for apps, daemon and `scripts/perf.sh`; not wire. Read `docs/internals/perf.md` before adding, renaming or moving a signpost.
- Trust per workspace (177, #1271): `ProjectTrustTarget`, `SetTrustParams`, `TrustFileParams` take `sessionID?` (older daemon ignores it: root status). `Project.trustedClaudeFiles` persistence-only. `TrustSessionTargetWireTests`.
- `terminal.theme` (197, #1385, ADR 0049, `ProtocolFeature` since 197): `TerminalThemeParams{sessionID, scheme(light|dark), foreground?, background?}` -> `.accepted`; colours `#RRGGBB` via `TintHex.normalized` (malformed -> nil = the daemon's dark default), an unknown `scheme` fails the request; unknown session `notFound`; tools denied. The daemon keeps it per session in memory for its mirrors' OSC 10/11/12 and 996/997 answers. `TerminalThemeWireTests`.
- `Device.kind` (91, #433): `ClientKind?`, unknown/malformed -> nil. `DeviceKindWireTests`.
- Archive refusals (98, #656): `branchUnmerged` = owned branch with unmerged commits, `workspaceDirty` = uncommitted changes only; both recover with `force`. `BranchUnmergedWireTests`. `SessionArchiveParams.ifIdle|stopWork` (114, #836; false omitted): `ifIdle` refused `workRunning` (working agent, background task, terminal job), never `sessionBusy` (that is a held guard); clients archive unasked, ask only on it, then `stopWork` (stops work, unlike `force` keeps refusing dirty). `ArchiveIfIdleWireTests`. 175 (#1268): `ArchiveChildrenWireTests`.
- Pairing throttle (96, #524, ADR 0007): `PairingInfo.quiet` (true = no notification; omitted unless set, malformed nil), error `pairingPaused` (client: retryable `RemoteConnectError.pairingPaused`). `PairingThrottleWireTests`.
- Drain (89, #494, ADR 0006): `Hello.restartWhenIdle`/`VersionMismatch.drain` frozen (wrong type = nil). `DaemonDrainWireTests`. Hold flag (172, #1248, ADR 0040): `DaemonShutdownParams.holdNewWork`/`DaemonDrain.holdsNewWork`, missing = hold (read `holdsNewWork`/`holds`), frozen likewise. `DaemonDrainHoldWireTests`.

## Approvals
- Browser site (77, #321): retired (ADR 0039, list of what stays pinned and when it goes); only `browserSites.clear` is live.
- Person (87, #488, ADR 0005, `PersonApproval.swift`): `Hello.personTicket` invalid -> nil, never encoded. `person.approval` text daemon-worded; `origin` display only, never trust. No `NotificationKind`: `HostNotification` needs a session; clients notify from the event. `PersonApprovalWireTests`. `nonce` envelope (93, #515, ADR 0007): `ConnectionNonce{nonce}` (ticket rule; malformed fails the envelope, clients skip it), daemon's first frame on a local connection; `ConnectionNonceWireTests`. `Welcome.unverified` (95, #561): true only for an unverified local caller, else omitted; wrong type nil; display only. `WelcomeUnverifiedWireTests`.

- File previews (86, #474, ADR 0004): `files.read|readRange|watch` take absolute/`~/` paths; `FileChunk.version` opaque (restart when it changes); `FileContent.oversized` without `type` and unknown `FileChange` decode tolerant. Pinned `FilePreviewWireTests`.

## Layout reveal (81, #67, ADR 0001)
- `layout.reveal{sessionID, surface, selection?}` -> `.session`; event `layout.revealed` (same `LayoutRevealParams`) is one-shot UI: never persisted, clients ignore a surface they don't show (unknown kinds decode `.unknown`). Not `isLocalOnly`, no topic gate (like `layout.apply`); tools may send it, `ToolScope.admits` doesn't forward the event to them. Pinned `LayoutRevealWireTests`.

## Simulator

- Ids are UDIDs, host from `sessionID`. `simulatorNotAttached`: re-attach + retry recovers; `percolator-mcp` matches the code, never the text.
- `SimulatorAttached.ringName` local connections only. `SimulatorRingLayout` = shared-memory ring constants only (magic "PCLR", v1, 64-byte header, 3 slots).
- Video lane `SimulatorLaneMessage` (one `FrameKind.data` frame on a video stream) + frame `flags`: byte layout and every decode-nil case pinned by `SimulatorLaneWireTests`. `displayScale` = encoded width / native ring width (a downscale factor, NOT device scale).
- `SimulatorState` envelope is full replacement, newest-only. `SimulatorFoldParams.angle` 0...180 (daemon validates). `foldable`/`hinge`/`frames`/`litScreen` tolerant (nil = unknown/older daemon); UI picks screen by `hinge` when `litScreen` nil. `SimulatorFrame` rect in image-space points, top-left; PNG is 2x and draws buttons. UI-tree coords normalised 0-1 in displayed orientation. Placement/close via `layout.apply`.

- Screenshot full capture (78, #312; cache: `docs/internals/simulators.md`): `SimulatorScreenshot.full` (malformed -> nil) only when the inline PNG was downscaled; `path` "" for remote. `maxChunkBytes` 4 MiB; `maxSize` 64 MiB is a client-side refusal only. `SimulatorFullCaptureWireTests`.

## Browser

- `BrowserTab` live fields tolerant (`id`/`url` required). `contextID` local non-tool only. `browser.tabState` carries the full tab, newest wins. Errors `browserUnavailable`, `browserTaken`.
- Inspector (84, #416): `browser.inspector.open|close{tabID}` -> `.accepted`; live `BrowserTab.inspector{contextID?}` (contextID local only). Optional `surface` (`BrowserSurface` page|inspector, nil = page, omitted) on geometry/input/viewer.attach/media.attach/media.detach (90, #418; unknown fails the request) and `browser.viewer` (unknown -> nil). `BrowserInspectorWireTests`.
- `BrowserTab.appearance` (79) persisted light/dark override, nil = system; unknown/malformed decodes nil.
- `BrowserTab.favicon` (80, #398) persisted PNG `Data` (base64), rides `session.upserted`/`browser.tabState` to every client incl. remote; decodes nil unless `BrowserFavicon.isValid` (PNG signature + body, <= `maxBytes` 16 KiB = host `kMaxFaviconPngBytes`). `browser.setAppearance{tabID, appearance?}` (nil clears) -> `.accepted`; unknown value fails decode; person-only.
- `PublicSuffix` (`PublicSuffixData.swift` GENERATED: Core `Browser/AGENTS.md`); `PrivateHost` twins the host's `PrivateHostKey` (ADR 0024).
- `BrowserHostInput` (`browser.input` args form): throwing inits mirror host `input_policy` (rules incl. magnification range, which THROWS not clamps: `docs/internals/browser-daemon.md`); `hostRowsMatch` mirrors host `units_tests.cc`. Magnify is person-only (tool scope denies). 92 (#373): modifier key codes + mods 16 (Caps Lock); `takesOver` false for focus and modifier keys. `BrowserModifierKeyWireTests`.
- `browser.viewer` event, native UI, `browser.viewer.attach`, `browser.native.answer`: local non-tool only. Coding and `BrowserNativeAnswer`/geometry rules: `docs/internals/protocol.md` Browser viewer, read before changing them.
- Remote media (`BrowserMedia.swift`, `BrowserRemoteInput.swift`): remote connections send `remote` only; omitted when nil. Caps (`maxPixels`, `maxFps`, `maxModifiers` = host `kMaxRemoteMods`, `maxCommands`/`allowedCommands` = host `kRemoteCommands`) mirror the host. Read `docs/internals/protocol.md` before changing media caps, remote input fields or validation.
- `browser.cdp` (tool only): method must be `Domain.command` (<= 128 B), params object JSON <= 80 KiB (`validationProblem` on decode); a page-side CDP error is the answer, not a failure. `ToolResult.images` daemon-thumbnailed: long edge <= 640, each <= 256 KiB, <= 4; decode tolerant (oversize dropped, extra cut).
