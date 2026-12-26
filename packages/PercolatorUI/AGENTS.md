# PercolatorUI

Tokens + components of both apps (ADR 0002). In-process SwiftUI hosting builds no a11y tree: ids/structure need an app UI test. No `.xcstrings` here: `String(localized:bundle: #bundle)`. Read the area's section in `docs/internals/ui.md` before changing it.

## Rules
- Widths from `ContentWidth` + `.contentColumn(_:)`, never literals. Transcript rows lay out at `TranscriptColumn.contentWidth(forColumn:)`.
- Motion: every interactive show/hide/expand/resize animates via `Motion.toggle(reduceMotion:)`; never a bare flip. Plain `Button` header, not `DisclosureGroup`. Growing region below the transcript keeps the transcript end in view. Pending-request cards: text never truncates; tall content in `CappedScroll`, buttons outside.
- UIKit twins: every AppKit-backed view has an `#if os(iOS)` twin beside its macOS file or is wrapped in `#if os(macOS)`. Twins share one logic layer: behavior changes go there with package tests, never into one host.
- Shared view embedding a macOS-only host guards in place (iOS `EmptyView()` naming the twin). macOS-only SwiftUI API goes through `Platform.swift` helpers (add one; never `Color(nsColor:)`/`.buttonStyle(.link)` in a shared view). `PercolatorHome.root()`/`socket()`, `SocketConnector` macOS-only.
- Rules/presentation types pure (no AppKit/UIKit); views only draw.
- `AgentSurfaceView` kept across agents (ADR 0016): state in `AgentSurfaceState`, `@State` if same for all, or a guard leaf's `.id(session.agentID)`.
- Icon-only buttons: `.help` + `.accessibilityLabel`; in a bar or glass capsule `BarSymbol.font` + `.buttonStyle(.plain)`. Ids set in the view, never by the host. Never `.accessibilityIdentifier` on an NSViewRepresentable wrapping a scroll view.
- New notice: `NoticeKind` case + pure `Notice`, drawn by `NoticeStack`; never an own bar (`ui.md` Notices).
- Menu-like popover: `PopoverMenu` + `.menuRow`, never hand-drawn rows (`ui.md` Popover menus).
- Provider names: `ProviderDisplay.name(for:)`/`home(for:)`, never a literal. Counts: `count == 1` branches.

## Shared app logic
- `HostScope/`: one per host; new host-bound registry added here, closed in `stop()`, observers hold store/self weakly.
- `NotificationController` = the ONE `notificationEvents` consumer per host; identifiers `<host>|<session>[|agent|<id>|slot|terminal|<id>]`, `pairing-<id>`, `<host>|person|<id>` never change.
- Spawn plans, tool approvals = last transcript rows (never pinned); `SpawnApprovalRow` iOS sessions list only. Answers leave `ToolRow.decision` marks, never a record row. Read `ui.md` Pending approvals before changing.
- `SpawnApprovalModel`: arm 1 s; Allow N = the listed sessions (ADR 0032).
- `HostPairing` = the ONE add-and-follow of a host (removes a half-added host on refusal/cancel, never a re-invited one); `InvitationLinkInput` = link parse for both apps.
- A client without tab bars presents the daemon layout through `WorkspacePresentation` only.

## Transcript (`Agent/Transcript/`)
- Look at changes: `scripts/demo-sidebar.sh` ("transcript gallery" project). New row kind/state: Protocol `TranscriptGallerySamples` events + `TranscriptGallery.coverage` key.
- Core in `Transcript/Core/` (`TranscriptHostCore`, no `#if os`): host behaviour goes there (+`TranscriptHostCoreTests`); Mac table and iOS `TranscriptCollection` are adapters. Cell behaviour (slots, toggle hits, colours, insets) goes in shared `TranscriptCellPlacement`/`TranscriptPalette.spec`/`TranscriptColumn` + tests, never one cell. Never size the iOS canvas with the cell (`TranscriptCellDrawing`).
- Mac rows are `TranscriptDrawnCell`s at their layout's height + the row's gap below, never measured; no hosting root per row except the pending question (its hover = the table's pointer via `QuestionPointer`, never SwiftUI's alone: #770).
- No `insertRows` above a shown row: `renumberKeepingRowViews`.
- Custom-drawn rows (ADR 0014, `Agent/TranscriptLayout/`, CoreText, off main, colourless): a new `TranscriptRow` case needs its layout + tests. Read `docs/internals/transcript-layout.md` before changing layout, row kinds, selection, retarget, text motion, jump-to-message.
- Row state surviving cell reuse lives in `TranscriptRowState`, never row `@State`; new per-agent coordinator state: kept in `TranscriptMemory` or cleared in `retarget`.
- Surface body never reads `session.conversation`: `docs/internals/transcript-incremental.md`.
- Markdown: `AgentMarkdown` parses blocks for both layout and SwiftUI renderer; streamed blocks must equal the finished parse. New element: map in `AgentMarkdown` + layout + test. HTML = plain text, never a WebView; remote images never fetched or decoded, only `percolator-file` images draw (ADR 0007). SwiftUI rows never read text layout during layout; decorate in a `TextRenderer`. Read `docs/internals/agent-markdown.md` before changing renderer, chips/links, streaming, spacing.
- Fonts from `TranscriptType` or system styles; code colours `SyntaxPalette`. Drawn twin of `.opacity(f)` = `AppKitTranscriptColours.opacity`/`TranscriptPalette.opacity` (multiplies), never `withAlphaComponent`.
- Row spacing = ONE rule, `TranscriptGap` (#1338): layouts and SwiftUI rows carry no vertical insets; a row owns the gap under it (`TranscriptHostCore.gap(belowItem:)`, in its row height and its Mac cell: the message strip and its AX elements lie there, inside the cell).
- Metric types (`PromptBubbleMetrics`, `CodeBlockMetrics`, `ToolBodyMetrics`, `RawJSONTileMetrics`, `QuestionRecordMetrics`, `TurnActivityMetrics`, `ToolJobMetrics`) are shared by layouts and SwiftUI rows: a change moves both.
- Code blocks lay out every fold state; read what draws via `FoldGeometry`. Nested row scrollers never catch the wheel (`TranscriptWheelRouter`).
- Text motion only via `Motion.animatesText`; never for a warm agent's catch-up or before an agent's first content row; hosted tests run with it off unless they turn it on.
- Hosted tests suspend (`runMainLoop(for:)`, `Task.sleep`), never `RunLoop.main.run` or `performClick`; windows via `Support/TestWindow`. UI tests scope to `app.scrollViews["transcript"].firstMatch`.
- Style = `TranscriptStyle` (layouts `context.rowStyle`, SwiftUI `\.transcriptStyle`); values shared with panels only in `BaseTokens`. A row picks an archetype (line, card, request card, content block), never a literal size/radius/opacity (`TranscriptStyleLiteralGuardTests`; exception = allow-list entry + reason). A new row needs: an archetype, its states in `docs/internals/transcript-style.md` (read before changing styles), gallery events + key.
- Prompt = bubble (`PromptBlock`; subagents' `SubagentPrompt` never); a turn starts at `startsTurn`.

## Message actions
New action: declare ONLY in `MessageActions.actions(for:context:)` per `MessageKind`; side effects via `MessageActionContext` (add a default); id `message-action-<id>-<rowID>`; hidden buttons are absent from the AX tree. Queued rows: actions from `context.queue` (`QueueActions`). Fork needs `forkable` + `context.fork` + `AgentSurfaceRules.offersFork`.
Keyboard (Full Keyboard Access): `TranscriptTableView` is the key view and hands focus to a drawn row, which keeps the focused button (`MessageToolbarKeyFocus`, shown via `TranscriptChromeModel.keyboardFocus`); never SwiftUI focus in the overlay. Rows still refuse click focus (`acceptsFirstResponder`).

## Links
- Clicks: pure `LinkClickRoute` via `LinkOpener`; non-web, non-`mailto:` asks first; nothing reaches the system unasked. Links = native `.link` runs calling `openURL`, never a per-link view. Destination in a bubble, never `.help`. `.linkPreviews(_:files:item:)` once per SwiftUI row root. One stable `LinkPreviewer`/`TranscriptFiles` per surface (`!==`). Rules pure in `TranscriptFileLinks`; never rewrite streaming text. Read `docs/internals/links.md` before changing link hover/bubbles or bumping SwiftTerm.

## Terminal
- Hosts use only `TerminalRenderer`; SwiftTerm only in `SwiftTerm*.swift` (one class, both platforms). Keep `TerminalConformance` green. Never set SwiftTerm `font` (`setFontKeepingTerminalState`) or native colours (`apply(theme:)`). `NerdFontGlyphFallback.table` = cmap of the bundled font. Read `docs/internals/ui.md` Terminal before changing boundary/theme, `terminal-output.md` before parsing/parking/answers.

## Composer
- `text` = model string with `[Image #n]`/`[File #n]` tokens, display = one U+FFFC chip per token; selection via `ComposerSelection` (model UTF-16). Id `composer-field`: text view only. Focus = `Binding<Bool>` (`@State`, NOT `@FocusState`: hangs main).
- Only composer sends and notification Reply decline a pending request. Edits via `ComposerModel.Target`, never `onChange`; field text IS `draft.text`. Max 20 attachments.
- Drop: Mac `ComposerDropTarget` overlay, never `dropDestination`; iOS `ComposerDropDelegate` on the capsule, never an overlay. `ComposerDisabledReason` disables send/slash/attach/queue Edit+Send now; Interrupt stays.
- New slash command: `SlashCommandPlan`/`SlashCommandRouter` (pure), `SlashNativeDetails`, closure via `AgentSurfaceView`; nil closure -> sent as prompt. Popover picks NEVER run.
- ↑/↓ history (#613): rules only in `ComposerHistory` (per agent on `ComposerModel`); fields only report `ComposerCaretEdge`; queue take only via `QueueActions.edit`.
- Read `docs/internals/composer.md` before changing composer state, undo, key routing, prompt history, size menu, slash popover, typed Markdown, drop/paste.

## Capability-driven UI
- Provider facts only via `DaemonStore.providerInfo(for:)` + `ProviderInfo.effective(_:)`. New provider-specific UI: capability flag on `ProviderInfo` (wire addition), gate in UI, fallback for nil; never branch on provider id.

## Sidebar
- Rows take `SidebarRowContent`/`SidebarModel.Row`, never the store. Style/wording pure; selection never changes colours. Geometry from `\.sidebarGeometry`. Session rows ONE line; List rows take NO vertical inset (breaks tree trunk). Draw `displayGlyph`, never `glyph`; no activity icons at the trailing edge; rows hold and show no git changes. Spinner = CA rotation (`GlyphSpinnerArc`), never per-frame SwiftUI. Nesting/rollup/detach rules pure in Client (`SidebarModel`).
- A11y: `SidebarRowLeaf` always `.ignore` with combined label/id/value/help; controls are siblings. `ProjectTile(accessibilityID:)` value element must be `.isStaticText`. Never `NSCache` for tile images.
- Organize rules shared = `Sidebar/Organize/` (hosts keep only gestures); read `ui.md` Sidebar organize / Sidebar geometry before changing.

## Panels (`Panels/`, ADR 0050)
- Colours only via `PanelTint` (tint or `Role`), sizes only via `\.panelGeometry`; a new component or state adds a `PanelGallery.coverage` key + fixture page. Views (`Panels/View/`) draw from pure `PanelBodyState`/`PanelListRules`/`PanelText`/`PanelIDs`; every act goes through `PanelActionRunner` (confirmation first). Read `docs/internals/panels.md` before changing panel components, the tint rule or the gallery.

## Palette
- Logic pure; renderer shared (`Palette/View/`); sizes only from `\.paletteGeometry`, never a host-differing literal; ids `palette-*` in views; host gaps via `PaletteActions.capabilities`. A list's current pick = `isChecked` (trailing check), never a "checkmark" symbol.

## Files / Diff
- Diff views take `any DiffSource`, never `DiffSession`. Presentation pure (`FilePresentation`, `FilePreviewPresentation`); row ids `files-row-<path>`. One `EditorDocument` per view over `EditorSession`. Diff marks/wash/`+N −M`/file status: `DiffMarks` only; literals guarded as in Transcript. Read `ui.md` Files preview / Editor / Diff tab before changing.

## Simulator
- `RingReader` mirrors Core `FrameRing`: keep in step; size checks `>=`; never create/unlink; `shm_open` via dlsym.
- Frames never rotated by renderer/ring; rotation = `pictureDegrees(deviceState)` only. Device group = ONE `SimulatorFramedScreen`; touch layer outside, mapped via `SimulatorHitMap`. Overlays only via `SimulatorOverlay.make`; attachFailed from an explicit `attachError`, never `attachment == nil`.
- Read `ui.md` Simulator and `simulator-picture.md` before changing zoom, fold, ids, overlays, toast, touch mapping.

## Browser
- Remote-viewer rules shared by both apps, never forked: `ui.md` Browser remote viewer.
