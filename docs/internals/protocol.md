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

- Peers connect when each `current` >= the other's `minimumPeer` (`ProtocolWindow`, THE rule: daemon `VersionGate`, `DaemonClient`, `RemoteConnector`). A peer that sends no floor (< 163) is exact match. `minimumPeer` = `current` until #207 freezes it; raising it is deliberate (90-day rule, release script).
- Inside `minimumPeer...current` the pinned surface only grows (`ProtocolWindowGuardTests` over the `WireSurfaceTests` tables): a new request method needs a `ProtocolFeature(method:since:)` entry (clients gate on it, `DaemonClient` refuses locally with `unsupported`); a removal, a field made required or a renamed raw value keeps a shim (old request answered, old field sent) until the floor passes it.
- `ProtocolFloorGoldenTests`: request envelopes + minimal `Hello`/`Welcome` frozen per floor must keep decoding; freeze a set (`WireSurfaceTests.allRequests()`, one envelope per line) whenever `minimumPeer` moves.
- Unknown request method -> daemon answers `unsupported` (`UnknownRequestMethod`), malformed known one -> `invalidRequest`.
- The daemon filters an event or field for an older peer only where that peer would act wrongly (explicit `since` check at the send); otherwise it relies on client tolerance (undecodable events/envelopes skipped, unknown fields ignored).

## Browser viewer

- `browser.viewer` event (`cursor|caret|keyUnhandled|status`), native UI (`menu|fileChooser|permission|nativeCancelled`), `browser.viewer.attach`, `browser.native.answer`: local non-tool only.
- Hand-written coding `{kind, <kind>: payload}`: unknown kind / missing payload fails decode.
- `BrowserNativeAnswer` exactly one of `index` (-1 dismissed)/`paths`/`allow` (person's choice; `false` = Chromium DENY remembered per origin)/`dismiss` (must be true; every automatic refusal, page may ask again).
- `BrowserGeometryParams.x/y` both or neither, |v| <= 1e6.

## Diff

- `diff.blob` (165, #1153, `Diff.swift`): `{sessionID, path, side: base|current, sizeOnly?}` -> `diffBlob{size, data?}`; params strict; data nil over `DiffBlob.maxBytes` (= `AttachmentLimits.maxReadBytes`) or `sizeOnly`, malformed data decodes nil; missing side = `notFound`. Session-scoped (remote topic), tools denied. `DiffBlobWireTests`.
- Diff scopes (166, #1154, `Diff.swift`): `diff.subscribe|unsubscribe` take `DiffSubscribeParams{sessionID, scope?}` (nil = `session`, same JSON as `SessionTarget`), `DiffSummary.scope` (nil = session) routes pushes per scope; `commits` (newest first, <= `DiffCommit.maxListed` 50, bad entries dropped) + `commitsTruncated` (only true); `diff.commit{sessionID, sha}` -> `diffSummary` with `commit`; `diff.file|blob` `scope?`/`commit?` (both = decode fails). A sha on the wire = `DiffCommit.isValidSHA` (40/64 lowercase hex), strict in requests, nil in models (`Session.startHead`). `DiffTarget` = the Swift-side pair. Session-scoped (remote topic), `diff.commit` tools denied. `DiffScopeWireTests`.
