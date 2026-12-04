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
