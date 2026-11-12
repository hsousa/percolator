# PercolatorProtocol

Wire models, envelopes, frame codec, transport, Noise. No deps. Version bump rule: root `AGENTS.md`.

Recipe, new wire message/field: bump `ProtocolVersion.current`; add the new version's entries to every per-version table in `WireSurfaceTests` (request/response/event/envelope/errorCode/messageField/simulatorRawValue/promptFirstField/projectAndSnapshotFields; tables of untouched kinds = copy of previous, `+MessageFieldsNN.swift` files hold large ones); add `<Feature>WireTests` with golden JSON/bytes. New fields optional with tolerant decode (malformed -> nil) unless the feature is meaningless without it. Enum with unknown wire value: decode to a sentinel case, never fail the envelope (requests may fail instead: `appearance`, `surface`). `session:`-scoped requests need a session-id accessor (`Request.simulatorSessionID`-style) so the daemon demands `sub session:<id>`.

## Transport / limits

- Noise (`Noise/`): `Noise_XX_25519_ChaChaPoly_SHA256` via `FrameTransport` decorator on remote connections only, never the local socket. Invited variant `XXpsk0` (#176) has no external vector: fixed-ephemeral regression vector generated from this impl.
- Per-source limits (`WebSocketListener` upgrades, Core `ConnectionLimiter`) key by `PeerAddress.rateKey` (IPv6 /64, IPv4 + mapped by address, zone ignored, else raw), never the raw address (#523, ADR 0007).
- Accepted `WebSocketTransport` caps (#525, `HandshakeGatedTransport`): 1025 B until the handshake completes, then `maxUnadmittedMessageSize` (one sealed 64 KiB payload) + `maxUnadmittedBufferedBytes` 256 KiB unread (WS and `SecureTransport` streams, `UnreadBytes`) until `SecureTransport.admit()`; dialled transports never capped. Only the daemon gate calls `admit()`.
- `FrameTransport.maxPayloadLength` default `FrameCodec.maxFrameLength - 1`; `SecureTransport` lower. `DaemonServer.send` swaps an `internalError` for any response over `min(16 MiB, maxPayloadLength)`; assumes every transport's limit >= that envelope.
- `PromptQueue`: `maxItems` 20, `maxTotalTextBytes` 1 MiB (past either -> `invalidRequest`); decode drops items past limits or id > `maxIDBytes`; `maxEncodedBytes` ~7 MiB (incl. attachments) keeps queue + 4 MiB conversation window under the 16 MiB frame.
- Attachments (#130): `AttachmentID` = 64 lowercase hex SHA-256 (else decode fails); `UploadChunk` = `FrameKind.upload` (2), client->daemon only; `AttachmentLimits.maxReadBytes` 8 MiB (base64 answer fits a frame). Requests strict; `UserMessage`/`QueuedPrompt` attachments lossy (bad entries, number <= 0, duplicates dropped; > `maxPerPrompt` cut). `PromptAttachment.info` daemon-filled, ignored on `agent.prompt`.
- Image sizes (82, #271, `ImageSizing.swift`): `ImageSizePreset` original/large 2048/medium 1568/small 1024 (long edge, never upscaled; unknown value -> `original`; `standard` = large). `ImageResizer` = THE resize rule for client and daemon (stills only; PNG->PNG, JPEG->JPEG q0.85, else alpha ? PNG : JPEG; orientation applied, metadata kept; within edge -> nil = send as is). `attachment.derive{agentID,id,imageSize}` -> `.attachment`; `SimulatorScreenshotParams.imageSize` -> answer `attachmentSource` (full capture); project key `attachments.imageSize`. Pinned `ImageSizeWireTests`.
- Stream-id classes (top bits): reserved `0x8000_0000` (`TerminalData.reservedStreamFlag`/`isReservedStream`; no feature uses it: daemon refuses `terminal.subscribe` for such an id, both peers drop its data frames); simulator/browser video `0x4000_0000` (mask `0xC000_0000`, `isVideoStream` = top two bits `01`).

## Dates

`PercolatorJSON` encodes `Date` as ISO 8601 with ms fraction (wire + `StateStore`); decode accepts fractional then whole-second. Encoding drops sub-ms precision: never compare live model to decoded copy for change detection unless cut by `PercolatorJSON.wirePrecision` (`StateStore.insert` cuts `Session.createdAt`). Tie-break same-instant records by id. Pinned `WireSurfaceTests.dateEncodings`.

## Feature notes (only what the types don't say)

- `DeviceName` (#533) = THE cleaner for every name/title from elsewhere (`sanitized`/`cleaned`; validators refusing instead use `isClean`, e.g. `HostRegistry`): strips Cc/Cf/Zl/Zp (U+200D kept only inside an emoji ZWJ sequence), marks > 4 per character; cut 100 characters and 400 UTF-8 bytes. `DeviceNameTests`.
- `AgentNoticeLevel`: unknown string -> `.info`; non-string fails the enclosing `AgentEvent`/`ConversationItem` into `.unrecognized`.
- `session.fork`: `ProviderInfo.fork` missing = false; error `forkPointNotFound`.
- Provider recovery (85, #457): `providers.check` (no params) -> `.providers([ProviderInfo])`; `agent.setProvider{agentID, provider, clearConversation?}` (false omitted) -> `.agent`, error `conversationStarted`. `ProviderInfo.unavailableKind` (unknown/non-string -> nil) + `searchedPath` (malformed -> nil); `HostSettings.binaryPaths` (`[ProviderID: String]`, malformed -> nil). Pinned `ProviderRecoveryWireTests`.
- Notifications: `notifications.subscribe` replaces the connection's subscription (empty kinds = off); unknown `kinds` dropped. `NotificationKind.terminal` `title`/`body` = daemon-sanitized terminal text (OSC 9/777), the only content on that wire. `Session.firstPendingRequest`/`activeLimit(at:)` shared by `NotificationPolicy` and client.
- Sidebar: `SidebarEntry` hand-coded with explicit `kind`; `SidebarLayout` decodes lossy, unknown sorts read `manual`; `SidebarOp` synthesized enum coding pinned by golden JSON (case/label rename = wire break).
- Host settings: `HostSettingValue` is an object with exactly one of `bool/int/string/strings/unset` (`unset` must be `true`). Key allowlist enforced by the daemon (Core `Config/AGENTS.md`). `Snapshot.hostSettings` malformed -> nil, never fails welcome. Pool budgets are not in it.

- `Device.kind` (91, #433): `ClientKind?`, unknown/malformed -> nil. `DeviceKindWireTests`.
- Pairing throttle (96, #524, ADR 0007): `PairingInfo.quiet` (true = no notification; omitted unless set, malformed nil), error `pairingPaused` (client: retryable `RemoteConnectError.pairingPaused`). `PairingThrottleWireTests`.
- Drain (89, #494, ADR 0006): `Hello.restartWhenIdle`/`VersionMismatch.drain` frozen (wrong type = nil). `DaemonDrainWireTests`.

## Approvals
- Browser site (77, #321, `BrowserSites.swift`; daemon: `docs/internals/browser-daemon.md` site approval): unknown answer fails decode; error messages carry the site name only. `asker` (94, #547): nil = the agent, else daemon-worded origin of an unverified caller (wrong type nil, > 256 B cut at a character; display only). `BrowserSitesWireTests`.
- Person (87, #488, ADR 0005, `PersonApproval.swift`): `Hello.personTicket` invalid -> nil, never encoded. `person.approval` text daemon-worded; `origin` display only, never trust. No `NotificationKind`: `HostNotification` needs a session; clients notify from the event. `PersonApprovalWireTests`. `nonce` envelope (93, #515, ADR 0007): `ConnectionNonce{nonce}` (ticket rule; malformed fails the envelope, clients skip it), daemon's first frame on a local connection; `ConnectionNonceWireTests`. `Welcome.unverified` (95, #561): true only for an unverified local caller, else omitted; wrong type nil; display only. `WelcomeUnverifiedWireTests`.

- File previews (86, #474, ADR 0004): `files.read|readRange|watch` take absolute/`~/` paths; `FileChunk.version` opaque (restart when it changes); `FileContent.oversized` without `type` and unknown `FileChange` decode tolerant. Pinned `FilePreviewWireTests`.

## Layout reveal (81, #67, ADR 0001)
- `layout.reveal{sessionID, surface}` -> `.session`; event `layout.revealed` (same `LayoutRevealParams`) is one-shot UI: never persisted, clients ignore a surface they don't show (unknown kinds decode `.unknown`). Not `isLocalOnly`, no topic gate (like `layout.apply`); tools may send it, `ToolScope.admits` doesn't forward the event to them. Pinned `LayoutRevealWireTests`.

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
- `PublicSuffix` (public `site(forURL:|forHost:)`; `PublicSuffixData.swift` GENERATED, never edit): regeneration in Core `Browser/AGENTS.md`.
- `BrowserHostInput` (`browser.input` args form): throwing inits mirror host `input_policy` (rules incl. magnification range, which THROWS not clamps: `docs/internals/browser-daemon.md`); `hostRowsMatch` mirrors host `units_tests.cc`. Magnify is person-only (tool scope denies). 92 (#373): modifier key codes + mods 16 (Caps Lock); `takesOver` false for focus and modifier keys. `BrowserModifierKeyWireTests`.
- `browser.viewer` event (`cursor|caret|keyUnhandled`), native UI (`menu|fileChooser|permission|nativeCancelled`), `browser.viewer.attach`, `browser.native.answer`: local non-tool only. Hand-written coding `{kind, <kind>: payload}`: unknown kind / missing payload fails decode. `BrowserNativeAnswer` exactly one of `index` (-1 dismissed)/`paths`/`allow` (person's choice; `false` = Chromium DENY remembered per origin)/`dismiss` (must be true; every automatic refusal, page may ask again). `BrowserGeometryParams.x/y` both or neither, |v| <= 1e6.
- Remote media (`BrowserMedia.swift`, `BrowserRemoteInput.swift`): `maxPixels` 4096...4096*2304, `maxFps` 1...60; `BrowserMediaEndReason` unknown -> `.stopped`. `BrowserInputParams.remote` omitted when nil (v73 payloads stay byte-identical); remote connections send `remote` only. Positions are fractions 0...1; `modifiers` order shift 1, control 2, option 4, command 8 (`maxModifiers` 15 = host `kMaxRemoteMods`; the local `BrowserHostInput.modsMask` is 31, +Caps Lock 16); `validated()` clamps positions and wheel (+-10) and refuses non-finite, long strings (key.text <= `maxCharsBytes`), control chars, and commands not a unique list of <= `maxCommands` 8 from `allowedCommands` (= host `kRemoteCommands`, checked by `hostAllowlistMatches`); a `modifierKeys` code (#545, = host `IsRemoteModifier`) must be exactly its key (name, no text/commands, not `char`). `copy`/`cut` answer `.browserSelection` (<= 1 MiB).
- `browser.cdp` (tool only): method must be `Domain.command` (<= 128 B), params object JSON <= 80 KiB (`validationProblem` on decode); a page-side CDP error is the answer, not a failure. `ToolResult.images` daemon-thumbnailed: long edge <= 640, each <= 256 KiB, <= 4; decode tolerant (oversize dropped, extra cut).
