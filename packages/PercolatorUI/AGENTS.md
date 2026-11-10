# PercolatorUI

Tokens + components iOS reuses. Deps: Client only; third-party allowed here only (SwiftTerm, MarkdownView, tree-sitter). Never import Core. UI-test ids/suites: `apps/mac/UITests`, harness `apps/mac/AGENTS.md`. In-process SwiftUI hosting builds no a11y tree: ids/structure need a Mac UI test. No `.xcstrings` here: `String(localized:bundle: #bundle)`.

## Rules
- Widths from `ContentWidth` + `.contentColumn(_:)`, never literals. `RowHeightEstimator` clamps to `ContentWidth.conversation`: changing the token moves transcript + estimator.
- Motion: every interactive show/hide/expand/resize animates via `Motion.toggle(reduceMotion:)` (`@Environment(\.accessibilityReduceMotion)`, `.transition` on what appears); never a bare state flip. Same change as the UI flow. Use a plain `Button` header, not `DisclosureGroup` (XCUITest can't toggle it). A region below the transcript that grows must keep the transcript end in view (`TodoStripUITests`).
- Pure presentation/rules types (AppKit-free, tested without views); view code only draws. Time: inject `any Clock<Duration>` (root AGENTS.md ManualClock).
- Icon-only buttons: `.help` + `.accessibilityLabel`. Row/control ids are set inside the view, host never adds them. Never `.accessibilityIdentifier` on an NSViewRepresentable that wraps a scroll view (tags both: two matches).
- Strings naming the provider: `ProviderDisplay.name(for:)`/`home(for:)`, never "Claude" literal.

## Transcript (`Agent/Transcript/`)
- `TranscriptTable` = NSTableView, one `NSHostingController` view per cell (cells are hosting roots: any environment value/closure a row needs must be passed via `TranscriptTable.Input` -> `TranscriptCellContent`; table refreshes cells only when it changes, closures compare by `revision`/`!==`). AppKit-free shared: `TranscriptItem(Diff)`, `RowHeightEstimator`, `RowHeightCache`, `TranscriptRowState`, `TranscriptScroller`.
- Row state surviving cell reuse (expansion etc.) lives in `TranscriptRowState`, never row `@State`. Hover/confirmation flashes are local `@State`.
- Only near-viewport rows are hosted (far rows asked by accessibility get `TranscriptPlaceholderCell`). Expansion animates height; measurement/streaming never animate. Unpinned collapse keeps the row's bottom in place (`TranscriptScroller.anchor(_:keepingBottomOf:)`).
- Height-affecting change: update `RowHeightEstimator` with the same metric type (`PromptBubbleMetrics`, `ToolBodyMetrics.maxContentHeight` 240, `MessageActions.stripHeight` 24, `queuedCaptionHeight`, `attachmentRowHeight` 56).
- UI tests: `app.scrollViews["transcript"].firstMatch`, scope text lookups to it (whole-app queries slow). Hitch run (`TEST_RUNNER_PERCOLATOR_PERF=1`, `TranscriptScrollPerfUITests`) only for table/row-height/scroll changes, per root policy.
- User prompt = right-aligned bubble (`PromptBlock`), `[Image|File #n]` tokens rendered as runs inside the one `Text` (`PromptTokenRuns`, same regex as send side `ComposerAttachments.tokenRegex`); raw `message.text` stays what Copy/retry use. Subagent rows (`messageActionsEnabled` off) use `SubagentPrompt`, never a bubble. Attachment tiles under the bubble outside its clamp (`PromptAttachmentRow`, entries without `info` dropped, first per number wins).

## Message actions (`Agent/MessageActions/`)
New action: declare ONLY in `MessageActions.actions(for:context:)` per `MessageKind` (toolbar order; streaming reply none); side effects via `MessageActionContext` (environment; add a default or pass through `TranscriptCellContent`); id `message-action-<id>-<rowID>`; macOS strip height fixed (`stripHeight`) so revealing never changes row height; elsewhere `.contextMenu`. Hidden toolbar buttons are absent from the AX tree: tests read existence+hittable.
- Queued rows (#148): `TranscriptRow.queued` between reply and `agentExit`; actions from `context.queue` (`QueueActions`; host bumps `revision` when `canEdit`/`locked` changes; each lock reason its own bit). Edit/Send now disabled while `locked` (`ComposerDisabledReason`) or composer holds text (Edit).

- Fork action: needs `forkable` (`TranscriptBuilder.rows(markingForkPoints:)`) + `context.fork` + `AgentSurfaceRules.offersFork`.

## LinkPreview (`Agent/LinkPreview/`)
- Click opens via host closure (`LinkPreviewer.open(url, commandDown)`, UI only reports; host decides plain vs cmd). Hover card is #244, nothing presents it on click. Never register a `MarkdownLinkRenderer` (splits paragraphs into FlowLayout: taller rows, per-block selection); links stay native `Text` `.link` runs calling `openURL`. `.linkPreviews(_:item:)` once on `TranscriptCellContent` root. One stable `LinkPreviewer` per agent surface (compared by `!==`).

## Terminal (`Terminal/`)
- Never assign SwiftTerm `font` directly after `configure()`: its setter resizes -> soft reset (DECSTR) of a running TUI. Use `setFontKeepingTerminalState` (pinned by `TerminalFontApplyTests.aLiveFontChangeKeepsTerminalModes`; re-check on SwiftTerm bump). Font via `TerminalFontSetting` (clamp 9...24); assign only when name/size differ.
- `NerdFontGlyphFallback.table` = exact cmap of bundled `Resources/Fonts/SymbolsNerdFontMono-Regular.ttf` (unmodified, license file shipped beside it); `tableMatchesTheBundledFontsCmapExactly` pins both ways: replacing the font means regenerating the table. Deliberately unclaimed: U+2630, 2665, 26A1, 276C-2771.

## Composer (`Agent/Composer*`, `Agent/Attachments/`, `Agent/SlashCommandRouter.swift`)
- Field = `ComposerTextView` (TextKit 2 `ComposerNSTextView`); `text` = model string with `[Image #n]`/`[File #n]` tokens, display = one U+FFFC chip per token. Selection is `ComposerSelection` (model UTF-16); code replacing text sets selection itself. All offset math goes through `ComposerTokenText` (model <-> display offsets). Copy/cut/drag write model text. Id `composer-field` on the text view only.
- Undo: coordinator owns the field's `UndoManager` and swaps in a fresh one after each SwiftUI-side change (send clear, slash pick, attach) so Cmd-Z never restores a sent prompt. Binding differing from synced text while composing discards the composition first (else double send).
- Focus: `Binding<Bool>` (`@State`, NOT `@FocusState`; `.focused` on the representable hung main). Disabled via `ComposerDisabledReason` (`.terminal` wins over `.providerUnavailable`, `AgentSurfaceRules.composerDisabled`): both disable send/slash/attach/queue Edit+Send now; only `.terminal` hides Interrupt.
- Keys: `doCommand(by:)` -> `onKey(ComposerKey)` (bare keys only, not while composing) -> `handleSlashKey`; unhandled Return -> `onSubmit` (sends only while no popover: `SlashPopoverRules.submitsOnReturn`). Shift-Return always newline.
- Draft: `ComposerDraft` (host-owned, one per window per agent, outlives view). Decisions pure in `ComposerAttachmentFlow`; sends clear text only if unchanged (`draftAfterSend`/`draftAfterCommand`). Max 20 attachments; `/...` sends ignore them.
- Drop: `ComposerDropTarget.DropView` NSView overlay over the capsule, never SwiftUI `dropDestination` (AppKit routes by registered types; the field registers file URLs). Paste: `ComposerPasteMonitor` local monitor takes files/images only when first pasteboard item is image/no string; else field's own `paste:`.
- New slash command: add to `SlashCommandPlan`/`SlashCommandRouter` (pure), native name+details in `SlashNativeDetails` (localized), closure through `AgentSurfaceView`; nil closure/status bar -> sent as prompt. `/model` accepts unlisted full ids (`SlashSettingsResolver.isFullModelID`, Claude only). Provider details from `DaemonStore.slashCommandDetails(for:)`, not persisted (missing entry = Return runs bare).
- Slash popover (`SlashCommandPopover`, rules pure in `SlashPopoverRules`/`SlashPopoverPlacement`/`SlashAnchorRules`): token = maximal non-whitespace run at caret starting with `/` at text start/after whitespace, no other `/` in it. Return runs only when `isWholeField` and exact/prefix/boundary match without hint (`SlashMatchTier.isWeak` otherwise completes only); mid-prompt Return/click only complete. Popover is drawn by `SlashPopoverLayer` via `.overlayPreferenceValue` at GLOBAL frames minus the layer origin (an `Anchor`/`proxy[anchor]` gave a wrong x). Anchor (`ComposerAnchor`) must match same offset AND same text before it, else `.pending` (draw nothing). Side must depend on geometry only (preferred height = max possible), so typing never flips it. Report anchors deferred (`anchorTask`), never in the update pass.

## Capability-driven UI (#222)
- Gates: `/terminal` `terminalHandoff`; tasks UI `backgroundTasks` (`TasksGating`); turn cost `cost`; `limit-usage` `ProviderInfo.usageURL`. `ProviderChoices` = shared picker rule; Claude status-bar modes always `StatusBarModel.claudeModes`.
- Provider facts only via `DaemonStore.providerInfo(for:)` + ONE rule `ProviderInfo.effective(_:)`; `AgentSurfaceView(provider:)` publishes `\.providerInfo` (also into table cells via `TranscriptTable.Input.providerInfo`). New provider-specific UI: add a capability flag to `ProviderInfo` (wire addition: bump ProtocolVersion), gate in UI, give the nil/absent case a fallback; never branch on provider id.

## Sidebar (`Sidebar/`)
- Row views take `SidebarRowContent`/`SidebarModel.Row`, never the store. Style/wording decisions pure (`StatusGlyphStyle`, `ProjectTileStyle`, `SidebarRowStyle`, `SidebarRowText`); selection never changes colours.
- Alignment: title x = project name x = `SidebarMetrics.sessionTextInset(projectLeading:)`; tests measure via `SidebarLayoutAnchors` (anchor preferences, no runtime measuring).
- A11y: text block = `SidebarRowLeaf`, always `.ignore` with combined label/id/value/help, never flips type; controls are siblings (approval buttons below, header `+` in an overlay over a hidden slot copy). `ProjectTile(accessibilityID:)` value element must be `.isStaticText` or XCUITest reads "".
- `ProjectTile` image keys include host+project+pixels+token (tokens collide across projects/hosts); preview decodes under a distinct `preview\n...` key.

## Files tab (`Files/`)
- Everything shown is pure `FilePresentation` (sidebar/body/header); tree selection via `FileTreeModel.choose`. Folder rows are `.selectionDisabled` (click toggles via tap; ↑/↓ skip folders); row ids `files-row-<path>` (truncation notes use `files-truncated-<dir>` so no entry name collides).

## Simulator (`Simulator/`)
- `RingReader` is the app's copy of Core `FrameRing` (UI can't import Core): keep both in step, constants shared via Protocol `SimulatorRingLayout`. Size checks use `>=` never `==` (macOS page-rounds). Never create/unlink; `shm_open` via dlsym (2-arg).
- Frames are never rotated by the renderer or ring header (worker writes 0): rotation comes only from `pictureDegrees(deviceState)`, the ONE value the picture, device group and touch layer share.
- Device group (`SimulatorDeviceGroup`): device laid out UPRIGHT (size independent of orientation); rotation = `rotationEffect` + `scaleEffect` about centre, rect changes snap (AppKit frames can't ease), frame layers fade via own `Motion.toggle` transitions. Always ONE `SimulatorFramedScreen` (never branch on `.zero`/attachment: a rebuild would reset ring/video view, touch layer, keyboard focus). Touch layer is laid OUTSIDE the device group at final `screenLayout.screen` (AppKit hit-tests ignore SwiftUI transforms);
- Overlay priority (`SimulatorOverlay.make`): unavailable > fused > notBooted > attachFailed (explicit `attachError`, never keyed off `attachment == nil`) > decodeFailed > elsewhere > connecting > noPicture > none. Recover for fused+attachFailed; Retry/Show Here -> `actions.retryDecode`.
- `RingRenderer`: copies into 4 reused IOSurfaces (2-3 skipped frames at 120 Hz; surface picks its own stride, copy row by row); adaptive timer, not a free-running 60 Hz one (beats against writer); callbacks re-checked against `generation`, never under the lock. Perf: `PERCOLATOR_PERF=1 scripts/test.sh PercolatorUI --filter RingRendererThroughput 2>&1 | grep 'fps ring'` (alone).
