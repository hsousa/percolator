# PercolatorProtocol

Wire models, envelopes, frame codec, transport, Noise. No deps.

Recipe, new wire message/field: bump `ProtocolVersion.current`; add the new version's entries to every per-version table in `WireSurfaceTests` (request/response/event/envelope/errorCode/messageField/simulatorRawValue/promptFirstField/projectAndSnapshotFields; untouched kinds = copy of previous; `+MessageFieldsNN.swift` hold large ones); add `<Feature>WireTests` with golden JSON/bytes. New fields optional, tolerant decode (malformed -> nil) unless meaningless without. Enum with unknown wire value: decode to a sentinel case, never fail the envelope (requests may fail: `appearance`, `surface`). `session:`-scoped requests need a session-id accessor (`Request.simulatorSessionID`-style) so the daemon demands `sub session:<id>`.

## Transport / limits

- Noise only on remote connections (`FrameTransport` decorator), never the local socket. Invited variant `XXpsk0` has no external vector: regression vector generated from this impl.
- Per-source limits (`WebSocketListener`, Core `ConnectionLimiter`) key by `PeerAddress.rateKey`, never the raw address (ADR 0007).
- Accepted `WebSocketTransport` caps (`HandshakeGatedTransport`) lift only at `SecureTransport.admit()` (daemon gate only); dialled never capped. Read `docs/internals/protocol.md` before changing.
- Local socket: `SocketTransport` (POSIX) both ends; never `NWConnection` (`ENETDOWN` under load).
- Liveness: WS ping 15 s, `.silent` after 2 quiet intervals; paused own reader or `tolerateSilence` is never silence. Read `docs/internals/link-liveness.md` before changing.
- Loopback dials pin their local endpoint (`LoopbackSource`; `LoopbackSourceTests` scans the repo), else `EADDRINUSE`. Read `docs/internals/protocol.md` before changing.
- `DaemonServer.send` swaps an `internalError` for any response over `min(16 MiB, maxPayloadLength)`; every transport's limit must be >= that envelope. `PromptQueue.maxEncodedBytes` ~7 MiB keeps queue + 4 MiB conversation page under the 16 MiB frame.
- Attachments: `UploadChunk` = `FrameKind.upload`, client->daemon only; `AttachmentLimits.maxReadBytes` 8 MiB (base64 fits a frame); `PromptAttachment.info` daemon-filled.
- `ImageResizer` = THE resize rule (client + daemon). Stream-id classes: read `docs/internals/protocol.md` before adding a stream kind.

## Dates

`PercolatorJSON` encodes `Date` ISO 8601 with ms fraction; sub-ms precision dropped: never compare live model to decoded copy unless cut by `PercolatorJSON.wirePrecision`. Tie-break same-instant records by id.

## THE-rule types (one home each, never re-implement)

`DeviceName` (every name/title from elsewhere; `isClean` for refusing validators), `ImageResizer`, `PushAwayRules`, `AutoCompactRules`, `AgentSettings.isDangerous(mode:for:)`, `TextOT` (daemon + clients), `SlashCommandUse.recorded/score(at:)`, `BrowserFavicon.isValid`, `EmojiRule` (one emoji: daemon + clients), `DisposableRule.check`, `DiffCommit.isValidSHA`, `Session.firstPendingRequest`/`activeLimit(at:)`, `RemoteKey` (remote normalisation) + `ProjectResolver` (remote -> projects, #1411), `CloneSource` (what may be cloned: hostile text in, one URL git can't misread out; daemon + clients, #1726), `GitHubAddress` (what a github.com address may name: its parts reach `gh`), `WorkItemRecognizer` (issue address -> `WorkItem`, ADR 0066: a new tracker = an entry in its table + address tests; `WorkItem.key` is persisted, so changing how one is made orphans stored sessions; compare with `isSameItem`; app and daemon callers pass the host's `projects`, else a self-hosted Forejo is never recognised).

## Invariants by area (full notes: `docs/internals/protocol.md` Feature wire notes; read before changing the feature)

- Live state (`toolActivity`, `compaction`): never an item, never persisted. `layout.revealed`: one-shot UI, never persisted, no topic gate, `ToolScope.admits` doesn't forward it to tools.
- `agent.context` replaces `session.upserted` for a context-only change: clients read `DaemonStore.context(ofAgent:)`; stored `Agent.context` lags until the next upsert.
- Tool connections: Core `RequestHandler.allows` is an allowlist (default deny), so a new request is person-only unless added there. Notes say "tools denied" for e.g. `attachment.movePending|discardPending`, `session.visible`, `usage.refresh`, `slashCommands.used`, `diff.blob|commit`, `editor.*` but `editor.selection`, `browser.setAppearance`/input/geometry. Disk: only a request scoped to the tool's own session, reclaim `automatic` items only, and `disk.skipped` of its session's project (`sessionID` strict: malformed never reads as the whole project).
- Strict-decode params: a malformed scope/id never widens (history search scope, `sessionID` on disk, `client.activity.state`, pending-attachment params).
- Lossy decode: lists/maps of entries drop bad entries (`SidebarLayout`, `QueuedPrompt` attachments, `SlashCommandUse` maps, tool images); unknown sidebar sort reads `manual`.
- Frozen handshake fields (`Hello.restartWhenIdle`, `VersionMismatch.drain`, `DaemonShutdownParams.holdNewWork`): wrong type = nil, missing hold = hold.
- Retired: `Project.homeSessionID`, `Surface.home` (decodes `.unknown`, `droppingRetiredHome()`), `AgentSetProviderParams.clearConversation` (kept on the wire, ignored), browser-site approvals (only `browserSites.clear` live, ADR 0039).
- `Welcome.unverified`, `person.approval.origin`: display only, never trust. `Hello.personTicket` invalid -> nil, never encoded. No `NotificationKind` for person approval (`HostNotification` needs a session; clients notify from the event).
- Host settings: `HostSettingValue` one of `bool/int/string/strings/json/unset`; key allowlist enforced by daemon; `Snapshot.hostSettings` malformed -> nil, never fails welcome.
- `session.removed` only for a `.creating` session whose checkout failed; sessions otherwise end archived.
- `SidebarOp` coding pinned by golden JSON: case/label rename = wire break.
- `Perf` (not wire): signposts; read `docs/internals/perf.md` before adding/renaming one.
- Slot timelines, Disk, Diff, Text OT + Editor, Browser viewer/media caps: read `docs/internals/protocol.md` before changing.

## Simulator

- Ids are UDIDs, host from `sessionID`. `simulatorNotAttached`: re-attach + retry; `percolator-mcp` matches the code, never the text.
- `SimulatorAttached.ringName` local only; `SimulatorRingLayout` = ring constants only. `displayScale` = encoded width / native ring width (downscale factor, NOT device scale).
- `SimulatorState` = full replacement, newest-only; `foldable`/`hinge`/`frames`/`litScreen` tolerant (nil = unknown/older daemon). UI-tree coords normalised 0-1 in displayed orientation. Placement/close via `layout.apply`.
- Full capture cache: `docs/internals/simulators.md`.

## Browser

- `BrowserTab` live fields tolerant (`id`/`url` required); `contextID` local non-tool only; `browser.tabState` full tab, newest wins.
- `browser.viewer`, native UI, `viewer.attach`, `native.answer`: local non-tool only. Remote media/input caps mirror the host (`kMaxRemoteMods`, `kRemoteCommands`, `kMaxFaviconPngBytes`); `BrowserHostInput` mirrors host `input_policy` (throws, never clamps: `docs/internals/browser-daemon.md`); `PrivateHost` twins host `PrivateHostKey` (ADR 0024); `PublicSuffixData.swift` is GENERATED (Core `Browser/AGENTS.md`).
- `browser.cdp` (tool only): `Domain.command` <= 128 B, params <= 80 KiB; `ToolResult.images` long edge <= 640, <= 256 KiB each, <= 4.
