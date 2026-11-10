# PercolatorProtocol

Wire models, envelopes, frame codec, transport, Noise. No deps. Version bump rule: root `AGENTS.md`.

Recipe, new wire message/field: bump `ProtocolVersion.current`; add the new version's entries to every per-version table in `WireSurfaceTests` (request/response/event/envelope/errorCode/messageField/simulatorRawValue/promptFirstField/projectAndSnapshotFields; tables of untouched kinds = copy of previous, `+MessageFieldsNN.swift` files hold large ones); add `<Feature>WireTests` with golden JSON/bytes. New fields optional with tolerant decode (malformed -> nil) unless the feature is meaningless without it. Enum with unknown wire value: decode to a sentinel case, never fail the envelope. Remote connections: any `session:`-scoped request must expose `Request.simulatorSessionID`-style session id so the daemon gate demands `sub session:<id>` (`notSubscribed`).

## Transport / limits

- Noise (`Noise/`): `Noise_XX_25519_ChaChaPoly_SHA256` via `FrameTransport` decorator on remote connections only, never the local socket. Invited variant `XXpsk0` (#176) has no external vector: fixed-ephemeral regression vector generated from this impl.
- `FrameTransport.maxPayloadLength` default `FrameCodec.maxFrameLength - 1`; `SecureTransport` lower. `DaemonServer.send` swaps an `internalError` for any response over `min(16 MiB, maxPayloadLength)`; assumes every transport's limit >= that envelope.
- `PromptQueue`: `maxItems` 20, `maxTotalTextBytes` 1 MiB (past either -> `invalidRequest`); decode drops items past limits or id > `maxIDBytes`; `maxEncodedBytes` ~7 MiB incl. attachments keeps queue + 4 MiB conversation window under the 16 MiB frame.
- Attachments (#130): `AttachmentID` = 64 lowercase hex SHA-256 (else decode fails); `UploadChunk` = `FrameKind.upload` (2), client->daemon only; `AttachmentLimits.maxReadBytes` 8 MiB (base64 answer fits a frame). Requests strict; `UserMessage`/`QueuedPrompt` attachments lossy (bad entries, number <= 0, duplicate numbers dropped; > `maxPerPrompt` cut). `PromptAttachment.info` daemon-filled, ignored on `agent.prompt`. `session.create` has no attachments.
- Stream-id classes (top bits): reserved `0x8000_0000` (`TerminalData.reservedStreamFlag`/`isReservedStream`; no feature uses it: daemon refuses `terminal.subscribe` for such an id, both peers drop its data frames); simulator/browser video `0x4000_0000` (mask `0xC000_0000`, `isVideoStream` = top two bits `01`).

## Dates

`PercolatorJSON` encodes `Date` as ISO 8601 with ms fraction (wire and `StateStore` files); decode accepts fractional then whole-second. In-memory dates have sub-ms precision the encoding drops: never compare live model to decoded copy for change detection unless cut by `PercolatorJSON.wirePrecision` (`StateStore.insert` cuts `Session.createdAt`). Tie-break same-instant records by id. Pinned `WireSurfaceTests.dateEncodings`.

## Feature notes (only what the types don't say)

- `ProviderID` is `CodingKeyRepresentable` (`[ProviderID: X]` = JSON object).
- `AgentNoticeLevel`: unknown string -> `.info`; non-string fails the enclosing `AgentEvent`/`ConversationItem` into `.unrecognized`.
- `WireSurfaceTests` also pins `ConversationItem` type strings and `ClientKind` raw values.
- `session.fork`: `ProviderInfo.fork` missing = false; error `forkPointNotFound`.
- `ServerSource` wire is exactly one of `{"terminal":id}`/`{"agent":id}`.
- Notifications: `notifications.subscribe` replaces the connection's subscription (empty kinds = off); `kinds` drops unknown strings. `NotificationKind.terminal` `title`/`body` are daemon-sanitized terminal text (OSC 9/777), the only content on that wire. `Session.firstPendingRequest`/`activeLimit(at:)` shared by daemon `NotificationPolicy` and client.
- Sidebar: `SidebarEntry` hand-coded with explicit `kind`; `SidebarLayout` decodes lossy, unknown sorts read `manual`; `SidebarOp` synthesized enum coding pinned by golden JSON (case/label rename = wire break).
- Host settings: `HostSettingValue` is an object with exactly one of `bool/int/string/strings/unset` (`unset` must be `true`). Key allowlist enforced by the daemon (Core `Config/AGENTS.md`). `Snapshot.hostSettings` malformed -> nil, never fails welcome. Pool budgets are not in it.
- `PromptExcerpt.make`, `LiveWork`, `PercolatorHome`, `TintHex` are shared here so clients and daemon agree.

## Browser site approval (77, #321, `BrowserSites.swift`)
- `browserSites.list{project}` -> `.browserSiteGrants{grants:[{site, decision allow|deny}], persisted: Bool?}` (false = grants file unusable, decisions last the daemon run; nil/malformed = persisted); `browserSites.revoke|clear{project, site}`; `browserSites.answer{requestID, answer allow|allowOnce|deny}` (unknown answer fails decode) -> `.accepted`; unknown/answered id `notFound`. Errors `siteDenied`, `approvalRequired` (messages carry the site name only).
- Events `browser.approval` (`BrowserApprovalRequest{id, sessionID, tabID?, project, site, url?, firstGrant}`; `url` scheme+host+port+path cut at 512 B, > `maxURLBytes` 2048 decodes nil; `firstGrant` missing = false) and `browser.approval.resolved` (id string). `NotificationKind.browserApproval`.
- All four methods and both events are NOT `isLocalOnly` (remote connections get the events; no topic filter); `browserSites.*` are person-only (tool scope `invalidRequest`). `clear` wipes cookies/storage of the site in the shared profile for every project (`project` informational, grants untouched) via host op `site.clear`. Pinned `[77]` in `WireSurfaceTests`; `BrowserSitesWireTests`.

## Layout reveal (81, #67, ADR 0001)
- `layout.reveal{sessionID, surface}` -> `.session`; event `layout.revealed` (same `LayoutRevealParams`) is one-shot UI: never persisted, clients ignore a surface they don't show (unknown kinds decode `.unknown`). Not `isLocalOnly`, no topic gate (like `layout.apply`); tool connections may send it, `ToolScope.admits` doesn't forward the event to them. Pinned `WireSurfaceTests+MessageFields81.swift`, `LayoutRevealWireTests`.

## Simulator

- Ids are UDIDs, host from `sessionID`. Errors: `simulatorUnavailable`, `workerFuse`, `simulatorNotAttached` (connection holds no hold on the udid; re-attach + retry recovers; `percolator-mcp` matches the code, never the text).
- `SimulatorAttached.ringName` local connections only. `SimulatorRingLayout` = shared-memory ring constants only (magic "PCLR", v1, 64-byte header, 3 slots).
- Video lane `SimulatorLaneMessage`: one `FrameKind.data` frame on a video stream: `TerminalData` header + tag u8 + BE body: 01 start, 02 config, 03 frame, 04 ack, 05 keyframeRequest, 06 stop; `laneVersion` 1, codec 1 hevc / 2 h264, `maxFramePayload` 4 MiB. `displayScale` = encoded width / native ring width (a downscale factor, NOT device scale). Decode bounds-checked: nil on non-video stream, unknown tag, short body, trailing bytes, overrun, unknown config codec; unknown start codec skipped; unknown stop reason = `.normal`. Goldens in `SimulatorLaneWireTests`.
- Frame `flags`: bit0 keyframe, bit1 refresh, bit3 region (4 x BE u16 after pts); bit2, 4-7 ignored. `start` optional tail after codecs: option byte (bit0 region, bit1 output w+h); unknown bits, short tail or trailing bytes make the whole message decode nil.
- `SimulatorState` envelope is full replacement, newest-only. `SimulatorFoldParams.angle` 0...180 (daemon validates). `foldable`/`hinge`/`frames`/`litScreen` tolerant (nil = unknown/older daemon); UI picks screen by `hinge` when `litScreen` nil. `SimulatorFrame` rect in image-space points, top-left; PNG is 2x and draws buttons. UI-tree coords normalised 0-1 in displayed orientation. Placement/close via `layout.apply`.

- Screenshot full capture (78, #312): `SimulatorScreenshot.full{id,size,path}` (tolerant: malformed -> nil) only when the inline PNG was downscaled; `path` = daemon temp file, "" for remote connections (only a local client reads it). `simulator.screenshot.read{sessionID,udid,id,offset,length}` -> `.simulatorScreenshotChunk{data,total}`: `length` <= `SimulatorFullCapture.maxChunkBytes` 4 MiB; clients refuse `size` > `SimulatorFullCapture.maxSize` 64 MiB (constant only); remote needs the session topic (`Request.simulatorSessionID`); denied to tools. Pinned: `WireSurfaceTests+MessageFields78.swift`, `SimulatorFullCaptureWireTests`.

## Browser

- `BrowserTab` live fields tolerant (`id`/`url` required). `contextID` local non-tool connections only. Event `browser.tabState` carries the full tab, newest wins. Errors `browserUnavailable`, `browserTaken`.
- `BrowserTab.appearance` (79) persisted light/dark override, nil = system; unknown/malformed decodes nil.
- `BrowserTab.favicon` (80, #398) persisted PNG `Data` (base64 on the wire); decodes nil unless `BrowserFavicon.isValid` (PNG signature + body, <= `maxBytes` 16 KiB = host `kMaxFaviconPngBytes`). Rides `session.upserted`/`browser.tabState` to every client incl. remote. `browser.setAppearance{tabID, appearance?}` (nil clears) -> `.accepted`; request with an unknown value fails decode; person-only (tool scope denies).
- `PublicSuffix` (`PublicSuffix.swift`, public `site(forURL:|forHost:)`, eTLD+1 by the real PSL; `PublicSuffixData.swift` GENERATED by `scripts/gen-public-suffix.py`, never edit): used by Core (approvals, site clear) and the Mac app (clear-site target). Rules: Core `Browser/AGENTS.md`.
- `BrowserHostInput` (`browser.input` args form): throwing inits mirror host `input_policy` (rules: Core `Browser/AGENTS.md`); `hostRowsMatch` mirrors host `units_tests.cc`. Magnify: `magnification` -0.99...10 THROWS out of range (not clamped; host `kMin/kMaxMagnification`); person-only, tool scope denies.
- `browser.viewer` event (`cursor|caret|keyUnhandled`), native UI (`menu|fileChooser|permission|nativeCancelled`), `browser.viewer.attach`, `browser.native.answer`: local non-tool connections only (Core `isLocalOnly`, `ToolScope.admits`). Hand-written coding `{kind, <kind>: payload}`: unknown kind / missing payload fails decode. `BrowserNativeAnswer` exactly one of `index` (-1 dismissed)/`paths`/`allow` (person's choice; `false` = Chromium DENY remembered per origin)/`dismiss` (must be true; every automatic refusal, page may ask again). `BrowserGeometryParams.x/y` both or neither, |v| <= 1e6.
- Remote media (`BrowserMedia.swift`, `BrowserRemoteInput.swift`): `maxPixels` 4096...4096*2304, `maxFps` 1...60; `BrowserMediaEndReason` unknown -> `.stopped`. `BrowserInputParams.remote` omitted when nil (v73 payloads stay byte-identical); remote connections send `remote` only. Positions are fractions 0...1; `modifiers` order shift 1, control 2, option 4, command 8 (`BrowserHostInput.modsMask`); `validated()` clamps positions and wheel (+-10) and refuses non-finite, long strings (key.text <= `maxCharsBytes`), control chars, and commands not a unique list of <= `maxCommands` 8 from `allowedCommands` (must equal host `kRemoteCommands`; `hostAllowlistMatches` reads `helpers/browser-host/src/remote_input.cc`). `copy`/`cut` answer `.browserSelection` (<= 1 MiB).
- `browser.cdp` (tool connections only; others `invalidRequest`): method must be `Domain.command` (<= 128 B), params object JSON <= 80 KiB (`validationProblem` on decode); a page-side CDP error is the answer, not a failure. `ToolResult.images` daemon-thumbnailed: long edge <= 640, each <= 256 KiB, <= 4; decode tolerant (oversize dropped, extra cut).
