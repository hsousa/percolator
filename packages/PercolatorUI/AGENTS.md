# PercolatorUI

Tokens + components of both apps (ADR 0002). UI-test ids/suites: `apps/mac/UITests`. In-process SwiftUI hosting builds no a11y tree: ids/structure need an app UI test. No `.xcstrings` here: `String(localized:bundle: #bundle)`.

## Rules
- Widths from `ContentWidth` + `.contentColumn(_:)`, never literals. Transcript rows lay out at `TranscriptColumn.contentWidth(forColumn:)` (capped at `ContentWidth.conversation`).
- Motion: every interactive show/hide/expand/resize animates via `Motion.toggle(reduceMotion:)` (`@Environment(\.accessibilityReduceMotion)`, `.transition` on what appears); never a bare state flip. Plain `Button` header, not `DisclosureGroup` (XCUITest can't toggle it). A growing region below the transcript must keep the transcript end in view. Pending-request cards (#583): text never truncates; tall content in `CappedScroll` (`PendingRequestLayout`), buttons outside it. Chrome: `Agent/PendingCard/` (#939).
- UIKit twins: every AppKit-backed view (NSView, `NSViewRepresentable`, NSTableView/NSTextView host) has an `#if os(iOS)` twin beside its `#if os(macOS)` file (transcript = UICollectionView, composer = UITextView) or is wrapped in `#if os(macOS)`. Twins share one logic layer: behavior changes go there with package tests, never into one host.
- iOS build (`generic/platform=iOS`): a shared view embedding a macOS-only host guards it in place (`#if os(macOS)`, iOS `EmptyView()` naming the twin or where the iOS path lives). macOS-only SwiftUI API goes through `Platform.swift` (`linkButtonStyle()`, `checkboxToggleStyle()`, `Color.platformTextBackground`/`platformWindowBackground`, `PlatformImage` + `Image(platformImage:)`); add a helper there, never `Color(nsColor:)`/`.buttonStyle(.link)` in a shared view. `PercolatorHome.root()`/`socket()` and Client `SocketConnector` are macOS-only.
- Pure presentation/rules types (no AppKit/UIKit, tested without views); view code only draws.
- `AgentSurfaceView` kept across agents (ADR 0016): state in `AgentSurfaceState`, `@State` if same for all, or a guard leaf's `.id(session.agentID)`.
- Icon-only buttons: `.help` + `.accessibilityLabel`. Row/control ids set inside the view, never by the host. Never `.accessibilityIdentifier` on an NSViewRepresentable wrapping a scroll view (two matches).
- Provider names in strings: `ProviderDisplay.name(for:)`/`home(for:)`, never a "Claude" literal.

## App logic both apps share (ADR 0002)
- `HostScope/`: one `HostScope` per host. New host-bound registry: add here, close in `stop()`, observers hold store/self weakly. `warmSessions` 8 keeps agent/terminal leases across tab moves (#265). Wiring per app (iOS: `HostScopes`). Surface values: `AgentSurfaceInputs`; side inset: `agentBlockInset()`.
- `Notifications/`: `NotificationController` = the ONE `notificationEvents` consumer per host; identifiers `<host>|<session>[|slot|site|terminal|<id>]`, `pairing-<id>`, `<host>|person|<id>` (never change: delivered ones match). Seam `NotificationPosting`: `UserNotificationCenter` (both apps), `NullNotificationCenter`; rules `docs/internals/ui.md`.
- Spawn plans (#699, #1069), held messages (#701), tool approvals: last transcript rows on both apps (#941, #984: `PendingQuestion.Payload`), never pinned; `SpawnApprovalRow`/`HeldMessageRow` = iOS sessions list only. Answers leave `ToolRow.decision` marks (`DecisionLog` -> `DecisionMarkInsertion`), never a record row. Rules: `docs/internals/ui.md` Pending approvals. `SpawnApprovalModel`: arm 1 s, Allow N = the listed sessions (ADR 0032).
- Person approvals (#492): rules pure in `PersonApproval/`; `PersonApprovalNotifier` app-wide. Rules: `docs/internals/ui.md`.
- `Pairing/` (#433): `HostPairing` = the ONE add-and-follow of a host (address or invitation link; removes a half-added host on refusal/cancel, never a re-invited one), driven by the Mac's `AddHostModel` and iOS `PairingSheetModel`; messages take the device word (`device: "Mac"|"iPhone"`). `InvitationLinkInput` = link parse/preview/wrong-flavor copy for both apps (scheme passed in).
- `Hosts/` (#434) host button/header/state models, `Workspace/` (#435, iOS): a client without tab strips presents the daemon layout through `WorkspacePresentation` only. Details: `docs/internals/ui.md`.
- `Messages/`: `ErrorMessage` (error -> alert text; named so it never shadows Protocol `UserMessage`), `RunningWorkMessage`, `DaemonActionPrompt`, `RemoveProjectConfirmation`, `SessionControls`. Counts: explicit `count == 1` branches (no catalog plurals here).

## Transcript (`Agent/Transcript/`)
- Shared core (#983, `Transcript/Core/`, no `#if os`): `TranscriptHostCore` over `TranscriptViewport`; `TranscriptRowPainter`/`Palette`/`Symbols` paint. Host behaviour goes there (+`TranscriptHostCoreTests`); the Mac table is an adapter.
- `TranscriptTable` (macOS) = NSTableView of `TranscriptDrawnCell`s at their layout's height, never measured (#742: no hosting root per row but the pending question, #939; cells: `transcript-layout.md`). Context via `TranscriptTable.Input`, closures by `revision`/`!==`. Also shared: `TranscriptItem(Diff)`, `TranscriptColumn`, `TranscriptRowState`, `TranscriptScroller`.
- iOS (#984): `TranscriptCollection`, same core. Cell behaviour (view slots, toggle hits, colours, insets) goes in shared `TranscriptCellPlacement`/`TranscriptPalette.spec`/`TranscriptColumn` + tests, never one cell; UIKit cells: build + `--ui-ios` only. Never size its canvas with the cell (`TranscriptCellDrawing`, #1115).
- No `insertRows` above a shown row (#991): `renumberKeepingRowViews`.
- Custom-drawn rows (ADR 0014): `Agent/TranscriptLayout/` = CoreText, off main, colourless (`TextRole`); the builder lays out every row kind (a new `TranscriptRow` case needs its layout + tests). Read `docs/internals/transcript-layout.md` before changing it, row kinds, selection, retarget.
- Rows (`IncrementalTranscript`, #628), surface body never reads `session.conversation` (#638): `docs/internals/transcript-incremental.md`.
- Row state surviving cell reuse (expansion etc.) lives in `TranscriptRowState`, never row `@State`. Per agent (#795): the table writes position/pin/expansion to `TranscriptMemory` on leaving an agent and restores it in the first update showing it; new per-agent coordinator state = kept there or cleared in `retarget`. A pure cache of the row's input (`MarkdownBlock`'s `StreamingMarkdown`) may be `@State` (on reuse it sees other text, starts over).
- Agent Markdown (`Agent/Markdown/`): `AgentMarkdown` parses blocks for both the layout builder and the SwiftUI renderer; streamed blocks of the complete text must equal the finished parse (`StreamingMarkdownTests`). New element: map it in `AgentMarkdown` + layout + test. ADR 0007 (#519): HTML (block/inline) = plain text, never a WebView; a remote image is never fetched or decoded (http(s) = alt + host, linked); only `percolator-file` images draw. In SwiftUI rows nothing reads text layout during layout (preferences, `GeometryReader`, `Text.LayoutKey`): draw decorations in a `TextRenderer`. Read `docs/internals/agent-markdown.md` before changing the renderer, its chips/links, streaming (boundaries, tail closing) or spacing.
- Type (#660): fonts from `TranscriptType` (macOS 15 pt prose: only custom size) or system styles; code colours `SyntaxPalette` (>= 4.5:1).
- Drawn twin of SwiftUI `.x.opacity(f)` = `AppKitTranscriptColours.opacity(_:_:)` / `TranscriptPalette.opacity` (multiplies), never `withAlphaComponent` (replaces: label colours are translucent, #813). Pinned: `TranscriptDrawnColourTests`.
- Code block Wrap/Preview (#859): every state is laid out (`CodeBlockStack`, folds on `CodeBlockOptions` keys): a row's `pieces`/`texts` hold hidden states, read what draws via `FoldGeometry`. Diff blocks (#851: header, Copy, Open, gutter): same doc.
- Wheel (#550): rows' nested scrollers never take vertical wheel gestures they can't scroll: `TranscriptWheelRouter` sends them to the table per pure `TranscriptWheelRouting`. A new horizontal scroller in a row needs nothing; never catch the wheel in the row.
- Expansion animates height (both states laid out), landings/streaming never; toggled while pinned: `TranscriptBottomPadding` (#913, internals Pinned toggle); the task card (last row, #363) keeps the bottom. Text motion (#233, `Motion.animatesText` = `\.textMotion` (off under `-UITesting`) && !Reduce Motion): fades, sweeps, springs, follow slide, title typing (internals); never for a warm agent's catch-up (`AgentSession.isCatchingUp`) or before an agent's first content row; package hosted tests run with it off unless they turn it on. Read `docs/internals/transcript-layout.md` Text motion before changing them. Drawn-cell clicks: `Press`, buttons' `hitTest` nil.
- Open cost (#456): cells only around the viewport, each row asked of the layout store once per context; a width above the conversation column changes nothing. `TranscriptOpenCostTests`, `TranscriptOpenBenchmark`.
- Metric types (`TranscriptRowInsets`, `PromptBubbleMetrics`, `CodeBlockMetrics`, `ToolBodyMetrics`, `RawJSONTileMetrics`, `QuestionRecordMetrics`, `TurnActivityMetrics`, `ToolJobMetrics`) are shared by the layouts and the SwiftUI rows: a change moves both.
- Hosted tests suspend (`runMainLoop(for:)`, `Task.sleep`), never `RunLoop.main.run` (#452) or `performClick` (#825: run exits 0); polls have no deadline. Windows: `Support/TestWindow` (#883); beeps: `SystemBeep`.
- Jump to a message (#871: `AgentSurfaceState.show`): read `docs/internals/transcript-layout.md` Jump to a message before changing it.
- UI tests: `app.scrollViews["transcript"].firstMatch`, scope lookups to it. Hitch run `scripts/perf.sh`: policy `apps/mac/UITests/AGENTS.md`.
- User prompt = right-aligned bubble (`PromptBlock`); `[Image|File #n]` tokens = runs in the one `Text` (`PromptTokenRuns`, regex = `ComposerAttachments.tokenRegex`); Copy/retry use raw `message.text`. Subagent rows (`messageActionsEnabled` off): `SubagentPrompt`, never a bubble. Attachment tiles under the bubble outside its clamp (`PromptAttachmentRow`: no-`info` entries dropped, first per number wins).

## Message actions (`Agent/MessageActions/`)
New action: declare ONLY in `MessageActions.actions(for:context:)` per `MessageKind` (toolbar order; streaming reply none); side effects via `MessageActionContext` (environment; add a default, the table passes it to its chrome overlay); id `message-action-<id>-<rowID>`; macOS strip height fixed (`stripHeight`, `MessageStrip`; drawn rows: one table overlay); elsewhere `.contextMenu`, its room kept (`TranscriptColumn.messageStrip`). Hidden toolbar buttons are absent from the AX tree: tests read existence+hittable.
- Queued rows (#148): `TranscriptRow.queued` between `.activity` (#579) and `agentExit`; actions from `context.queue` (`QueueActions`; host bumps `revision` when `canEdit`/`locked` changes; each lock reason its own bit). Edit/Send now disabled while `locked` or composer holds text (Edit).
- Fork: needs `forkable` (`TranscriptBuilder.rows(markingForkPoints:)`) + `context.fork` + `AgentSurfaceRules.offersFork`.

## LinkPreview (`Agent/LinkPreview/`)
- Clicks: pure `LinkClickRoute` (#521, ADR 0007) via `LinkOpener`; host closures `LinkPreviewer.open(url, commandDown)`, `TranscriptFiles` (`openLocal` nil = nothing). Non-web, non-`mailto:` asks first (`LinkAskPrompt`/`LinkAsk`); nothing reaches the system unasked (modifier routes without previewer/files). Preview-tab Markdown too. Hover card = #244, nothing presents on click. Destination before opening = `LinkDestination` in a bubble, never `.help` (#535); read `docs/internals/links.md` before changing link hover, the bubbles or bumping SwiftTerm. Links = native `.link` runs calling `openURL`, never a per-link view (splits the prose `Text`). `.linkPreviews(_:files:item:)` once per SwiftUI row root (drawn rows: the host's `LinkOpener`). One stable `LinkPreviewer` per agent surface (`!==`).
- File links (#477, `Agent/FileLinks/`): rules pure in `TranscriptFileLinks` (mirror daemon `TouchedPaths`; rules in `links.md`). Never rewrites streaming text. `TranscriptFiles` = one per surface (`!==`, via `TranscriptTable.Input`); Save… quarantines (#536). Images, viewer, ids: `docs/internals/ui.md`.

## Terminal (`Terminal/`)
- Parse off main (#642), views park (#635): `docs/internals/terminal-output.md`.
- Never assign SwiftTerm `font` directly after `configure()`: its setter resizes -> soft reset (DECSTR) of a running TUI. Use `setFontKeepingTerminalState` (pinned by `TerminalFontApplyTests`; re-check on SwiftTerm bump). Font via `TerminalFontSetting`.
- `NerdFontGlyphFallback.table` = exact cmap of bundled `Resources/Fonts/SymbolsNerdFontMono-Regular.ttf` (unmodified, license beside it): replacing the font = regenerate it.

## Composer (`Agent/Composer*`, `Agent/Attachments/`, `Agent/SlashCommandRouter.swift`)
- Field = `ComposerTextView` (`ComposerNSTextView`/`ComposerUITextView`); `text` = model string with `[Image #n]`/`[File #n]` tokens, display = one U+FFFC chip per token. Selection: `ComposerSelection` (model UTF-16); code replacing text sets it. Twins' rules: `ComposerTokenText`, `ComposerStorage`, `ComposerMarkdownRestyle`, `ComposerPressRouting`. Copy/cut/drag write model text. Id `composer-field`: text view only.
- Read `docs/internals/composer.md` before changing composer state, undo, key routing (type-ahead #600, iOS field #1075), the image size menu, slash popover placement, typed Markdown (#129: styling = attributes only; shortcuts, list keys).
- Focus: `Binding<Bool>` (`@State`, NOT `@FocusState`: `.focused` on the representable hung main). `ComposerDisabledReason` (`.providerUnavailable`, `AgentSurfaceRules.composerDisabled`) disables send/slash/attach/queue Edit+Send now; Interrupt stays.
- Only composer sends (`sendTyped`) and a notification Reply decline a pending request (#930). A send under way shows in the transcript (`.sending`).
- Per-agent state: `ComposerModel` (#792; edits via its `Target`, never `onChange`). Draft: `ComposerDraft` (host-owned, per window+agent); field text IS `draft.text` (#395); `seedDraft` sets an existing draft too. Decisions pure in `ComposerAttachmentFlow`; Max 20 attachments; `/...` sends ignore them.
- Drop/paste: Mac `ComposerDropTarget` overlay, never SwiftUI `dropDestination`; iOS `ComposerDropDelegate` on the capsule, never an overlay. Read `docs/internals/composer.md` Drop and paste before changing either.
- New slash command: add to `SlashCommandPlan`/`SlashCommandRouter` (pure), native name+details in `SlashNativeDetails` (localized), closure through `AgentSurfaceView`; nil closure/toolbar -> sent as prompt. `/model` accepts unlisted full ids (`SlashSettingsResolver.isFullModelID`, Claude only). Provider details from `DaemonStore.slashCommandDetails(for:)`, not persisted (missing entry = no footer).
- Slash popover (`SlashCommandPopover`, rules pure in `SlashPopoverRules`/`SlashPopoverPlacement`/`SlashAnchorRules`): token rules live there. Picks only complete (`/name `), NEVER run (#1112); Return on an `.exact` row sends. Order (#824) and `maxVisibleRows`: `docs/internals/composer.md` Slash order. A send counts a run only per `SlashCommandPlan.usedCommand` (native unless rejected, or a command `known` lists) via `onSlashCommandUsed`.
- Bubble (#1071) = field + `ComposerToolbar` row, rules: `ComposerToolbarLadder`/`LiveStatus`, settings chip #1072 (`ui.md`). Popover context commands #935 failures -> `AgentSurfaceState.toast`.

## Capability-driven UI (#222)
- Gates: tasks UI `backgroundTasks` (`TasksGating`); turn cost `cost`; `limit-usage` `ProviderInfo.usageURL`. `ProviderChoices` = shared picker rule; Claude modes always `StatusBarModel.claudeModes`.
- Provider facts only via `DaemonStore.providerInfo(for:)` + `ProviderInfo.effective(_:)`; `AgentSurfaceView(provider:)` publishes `\.providerInfo` (into table cells via `TranscriptTable.Input.providerInfo`). New provider-specific UI: capability flag on `ProviderInfo` (wire addition), gate in UI, fallback for nil/absent; never branch on provider id.

## Sidebar (`Sidebar/`)
- Row views take `SidebarRowContent`/`SidebarModel.Row`, never the store. Style/wording pure (`StatusGlyphStyle`, `ProjectTileStyle`, `SidebarRowStyle`, `SidebarRowText`); selection never changes colours.
- Geometry: read `\.sidebarGeometry` (default `.mac`, iOS `.touch`), never a host-differing static metric (`ui.md` Sidebar geometry). Session rows ONE line (#894): provider/account/branch/shared/kind only in tooltip + label; header = tile + name (no home). Tree lines per row: List rows take NO vertical inset, or the trunk breaks. Rows hold and show no git changes (#589).
- Header `+` = `SidebarAddIcon`, `.plain`; project/group rows share the trailing padding.
- Draw `SidebarRowContent.displayGlyph`, never `glyph` (#924: build/queue = UI layer; priority in `ui.md`). No activity icons at the trailing edge.
- Hierarchy (#704): nesting/rollup/detach rules pure in Client (`SidebarModel`, `DetachConfirmation`); ids: same doc.
- Organize (#509): drop/reorder/group rules both apps share = `Sidebar/Organize/`; hosts keep only gestures. Read `ui.md` Sidebar organize before changing them.
- Spinner = CA rotation (`GlyphSpinnerArc`, #641), never per-frame SwiftUI.
- A11y: text block = `SidebarRowLeaf`, always `.ignore` with combined label/id/value/help, never flips type; controls are siblings (approval buttons below, header `+` in an overlay over a hidden slot copy, chevron `project-collapse-<name>`). `ProjectTile(accessibilityID:)` value element must be `.isStaticText` or XCUITest reads "".
- `ProjectTile` images: keys/cache in `ui.md` Sidebar geometry; never `NSCache` (#593).

## Palette (`Palette/`)
- Logic pure (`PaletteModel`, plugins, forms); renderer shared (#1081, `Palette/View/`: `PaletteResultsView`, `PaletteRowView`, `PaletteFormView`, `PaletteKeycaps`): hosts own field, footer, keys and presentation. Sizes only from `\.paletteGeometry` (`.mac` default, `.touch`), never a host-differing literal. Ids `palette-*` set in the views. Host gaps (#1082): `PaletteActions.capabilities` (no no-op rows); `CommandContext.unsupported` via `AppCommand.isAvailable(in:)`.

## Files tab (`Files/`)
- Diff tab (#1152): views take `any DiffSource`, never `DiffSession`; `docs/internals/ui.md` Diff tab.
- Everything shown is pure `FilePresentation` (sidebar/body/header); tree selection via `FileTreeModel.choose`. Folder rows are `.selectionDisabled` (click toggles via tap; ↑/↓ skip folders); row ids `files-row-<path>` (truncation notes use `files-truncated-<dir>` so no entry name collides).
- Preview tab (`Files/Preview/`, #476): all rules pure in `FilePreviewPresentation`; PDF id on the `PDFView`, never the wrapper. Read `docs/internals/ui.md` Files preview before changing kinds, toolbar actions or PDF/image views.

## Simulator (`Simulator/`)
- `RingReader` is the app's copy of Core `FrameRing`: keep both in step, constants shared via Protocol `SimulatorRingLayout`. Size checks use `>=` never `==` (macOS page-rounds). Never create/unlink; `shm_open` via dlsym (2-arg).
- Frames never rotated by renderer or ring header (worker writes 0): rotation = `pictureDegrees(deviceState)` only, shared by picture, device group, touch layer.
- Device group (`SimulatorDeviceGroup`): always ONE `SimulatorFramedScreen` (a rebuild resets ring/video, touch layer, focus); touch layer outside the group, mapped only through pure `SimulatorHitMap` (inverse of the drawing).
- Read `docs/internals/ui.md` Simulator before changing zoom, ids, overlay priority, the screenshot toast, the device group or touch mapping.
- Fold (#292): drawn screen = `SimulatorFold.target`, sequenced by `SimulatorFoldDriver`, lit != drawn = `pending` (input gated). Read `docs/internals/simulator-picture.md` before changing zoom, fold drawing, bends, the mirror, pending, `RingRenderer` or the iOS twins.
- Overlays only via `SimulatorOverlay.make`; attachFailed from an explicit `attachError`, never `attachment == nil`. Screenshot toast rules pure in `SimulatorToastFullResolution`, never truncated.
- iOS (#294): `SimulatorTabController` shared (app bits: `SimulatorScreenshotPlatform`); UIKit twins `*+iOS.swift` (lane only); touch = `RemoteViewer/TouchGestureTracker` (every lane viewer's; no source types).

## Browser (`Browser/`)
- Remote-viewer rules shared by both apps (#444), never forked. Read `docs/internals/ui.md` Browser remote viewer before changing them or the iOS page.
