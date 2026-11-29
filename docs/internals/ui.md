# PercolatorUI internals

How-it-works and id lists for shared UI. Invariants: `packages/PercolatorUI/AGENTS.md`. Transcript, Markdown, composer, links, terminal and simulator picture have their own internals docs.

## Person approvals (#492)

- Rules pure in `PersonApproval/`: `PersonApprovalPresentation.choose` (active + eligible window, its host's oldest, presented one sticks, none if `unverified`); `PersonApprovalSheetModel` (Allow once/Deny, arms 1 s per appearance, Return = Deny); `PersonApprovalNotices.visibleHosts`.
- `PersonApprovalNotifier` (app-wide, every host) posts each hidden request once while pending (a reconnect replay posts again), removes on vanish or host visible; no actions, click = `NotificationClick.personApproval(host)`.

## Hosts and workspace (#434, #435)

- `HostStateModel` (copy takes the device word: `detail(device:)`), `HostButtonModel` (nil without hosts; unknown selection -> This Mac, else first host; `badgeCount` = other hosts' waiting + unread), `HostHeaderModel` (iOS title/subtitle). `Sidebar/SidebarRowInputs` = row content/account/respondable request for both apps.
- `WorkspacePresentation` (iOS): popover sections, shown tab per column, unseen reveals, row ops via Client `TabMove`/`TabClose`; `NewTabKind`, `SurfacePlaceholder`.

## Agent Markdown (summary; details `agent-markdown.md`)

- `AgentMarkdown` parses blocks for both the layout builder and the SwiftUI renderer (ADR 0009/0010: preview tabs and the SwiftUI rows tests and subagent blocks host): adjacent headings/paragraphs at one indent = ONE `Text`; each list item and quote = own `ProseRow`; code, table, rule, file image = own views.
- SwiftUI finished blocks via `MarkdownBlockCache.cached`; a miss = `PendingMarkdown` (off-main parse, skeleton) unless `markdownParsesOnMiss` (iOS stack); streaming via `StreamingMarkdown`.

## File links and image viewer (#477, #536)

- Finished text with a `fileRow` + `\.transcriptFiles` is rewritten to `percolator-file:` links/images (never streaming); each such image = an `.image` block -> `InlineFileImage` at fixed `InlineImageMetrics.thumbnailHeight` (the drawn slot too).
- Thumbnails `HostScope.transcriptThumbnails` keyed (session, row, path), failures uncached.
- Viewer = `ImageViewerSheet` from `TranscriptFiles.viewing` (`AgentSurfaceView` `.sheet`; Save… -> `TranscriptFiles.saved` quarantines).
- Ids: `image-viewer(-copy|-save|-open-sidebar|-close|-name|-failed)`, `inline-image-<path>`, `inline-image-unavailable`, `tool-picture-<tool>-<n>`.

## Sidebar geometry

- Two geometries (`SidebarGeometry`, environment `sidebarGeometry`, #976): `.mac` (default = `SidebarMetrics`, the numbers below) and iOS `.touch(scale:)` (last bullet of the tree notes). Row views, `StatusGlyph`, `ProjectTile` and `SidebarSelectionBackground` read it.
- Full tree (#894): tile 26, `nameGap` 10 for tile → name AND glyph → title. Name x = `nameInset(projectLeading:)`; a session glyph starts `sessionGlyphIndent` (25) right of the tile's leading edge, its title at `sessionTextInset(projectLeading:)` (glyph + 10); `gutterCentre(textInset:)` = glyph centre. Measured via `SidebarLayoutAnchors`.
- Tree: trunk at `trunkX` (tile centre). `SidebarTrunkStub` = the header's bottom `headerVerticalPadding`, flush from the tile; each session row draws its piece (`SidebarTreeElbow`: ├ runs the full row, └ stops at `sessionElbowY` with a rounded corner). Title line is a fixed `sessionLineHeight` with `sessionRowVerticalPadding` above/below, so the elbow y is the same in every row (an approval part adds below). List rows get NO vertical inset (Mac `rowInsets`/`headerInsets` empty, iOS `ProjectTreeRow` zeroes all insets and lowers `defaultMinListRowHeight`), else the trunk breaks between rows.
- Touch (iOS, #976), `scale` = body text size / default, clamped 1...1.6: tile 28 (radius 8, symbol 15), glyph 16, `sessionGlyphIndent` 34, `titleGap` 16 (`nameGap` stays 10), `childIndent` 28, elbow radius 7 / gap 4, all but the radius and gap scaled. Unscaled: tile leading and trailing 16, header >= 52, session >= 44, no fixed title line (content centred; the elbow takes the title anchor's middle), disclosure 44x44 over a flat slot, idle ring `platformTertiaryLabel`. List: flat `.plain` as the Mac sidebar, no cards or separators; `Spacing.m` air atop a group header and a following project (inside its cell); group header = footnote semibold secondary label, chevron after the name, waiting badge while collapsed; beside the detail `listRowBackground` draws the inset selection wash (the Mac\'s radius and inset).
- Header trailing: `+` (room taken only while hovered/selected and with an `onNewSession`; iOS passes nil), then the collapsed rollup (`SidebarRollupStyle`: count + worst dot; wording "7 · 2 need you" in the leaf's `note` = tooltip + label). Collapse chevron (`project-collapse-<name>`, `SidebarGeometry.collapsePlacement`): Mac `.tile` = over the tile while hovered or collapsed; touch `.trailing` = after the rollup, always while there is a toggle (iOS: none while searching or without sessions), 44x44. Session trailing = `SidebarRowStyle.trailingItems` (parent marker, rollup, disclosure only). Build/task activity is the LEADING glyph (#924): `SidebarRowContent.displayGlyph` turns an idle/background row with a slot into `building` (hammer) / `queued` (hourglass); priority creating > waiting > stopped/missing > limited > working > failed/blocked/done > unread > building > queued > background > idle. Slot + tasks lines stay in tooltip/label.
- Hierarchy (#704, ADR 0012, depth 1): `SidebarModel.nested` moves each child under its parent (live, same project, itself top-level; else a plain row, cross-project = ↗ marker + "From <parent>"). `Row.isNested/parentName/children` (rollup)/`childrenCollapsed/plan`; `ProjectSection.rows` = display order incl. children, `visibleRows` drops a collapsed parent's. Child text inset = parent's + `childIndent` 22; the children's trunk at `childTrunkX` (parent glyph centre) leaves the glyph's bottom (`SidebarTreeNesting.parent`), ├/└ per sibling; the project trunk continues through a run while a top-level row follows the parent (`child(trunkContinues:)`). Trailing: marker, collapsed rollup, disclosure (`session-children-toggle-<name>`). Tooltip/label: "Children: 3 · 1 needs you" only while collapsed, plan line (`SpawnPlan.menuLabel`, #1069) in the tooltip only.
- Detach drop (Mac, `SidebarDrop`; children are rows of the same flat List): a child dropped below its parent/siblings reorders against the FLAT order (before the sibling that follows; after the last sibling = before its flat successor); anywhere else = `Target.detach` -> `scene.confirmingDetach` (`DetachConfirmation`: wording, placement ops sent after `session.detach`); a row dropped inside someone's run lands after the run. Menu detach lands right after the parent's run (`detachDestination`). iOS: long-press menu only.
- Mac drag previews: SwiftUI's preview renderer draws only shapes (no `Text`/symbols; AppKit-backed views show a yellow 🚫 placeholder), and the system snapshot carries the tree line, so session and project rows pass a bitmap (`SidebarDragImage.render` of `SidebarSessionDragPreview` / `SidebarProjectHeaderView(showsTrunk: false)`).
- Collapse: per client (`ClientSceneState.collapsedProjectKeys`, dropped by `reconciled(withProjects:)`); a collapsed project lists no rows (`SidebarRow.rows`), quick switch skips it, showing one of its sessions expands it.

## Palette renderer (#1081)

- `Palette/View/` draws the result list, rows and forms for both apps; the Mac `PaletteView` adds field, breadcrumb, host chip, footer and the ⌘K menu (`PaletteActionMenu`), keys through `PalettePanel`.
- `PaletteGeometry.mac` = the Mac panel's numbers (rows size to text, 6 pt selection, flat sections, choice = a button per option, each with its id). `.touch`: 44 pt rows, grouped section cards with dividers, choice = segmented `Picker` (one id `palette-form-choice-<field>`), trailing chevron on rows whose first action pushes a page or enters a scope (`showsChevron(for:)`).

## Files preview tab (`Files/Preview/`, #476)

- All rules pure in `FilePreviewPresentation`: kind = magic bytes over extension, text by extension; placeholders `preview-placeholder-<reason>`; toolbar: Open in Default App only This Mac, not failed or gone (host `actions` decide the rest), Save… only remote, Reveal in Files only workspace-relative paths; `keptOffset`/`keptPage`.
- `FileTextView` shared with the Files tab (`idPrefix`). PDF = `PDFPreviewView` (+iOS twin) over `PDFPreviewCoordinator` (replaces the document only on new bytes, keeps the page); id set on the `PDFView`, never the wrapper. Image zoom = `SimulatorZoom` rules.

## Simulator zoom, overlay, toast (#292, #312, #392, #393)

- `SimulatorZoom`: scale relative to fit, about the area centre, then offset; clamped to the body at fit; applied outside the group; area `.clipped()`. Per tab, not saved, fit on device change.
- Scroll pans only while `pans`; ⌘-drag pans; zoom keys (⌘=/⌘-/⌘0) only while the picture has focus (⌘1-9 = session switch).
- Ids: toolbar ≥ `inlineZoomMinWidth` `simulator-zoom-out|fit|actual|in`, narrower one `simulator-zoom-menu` (items by title); hint `simulator-zoom-hint` (+`-close`) while `pans`.
- Overlay priority (`SimulatorOverlay.make`): unavailable > fused > notBooted > attachFailed (explicit `attachError`, never keyed off `attachment == nil`) > decodeFailed > elsewhere > connecting > noPicture > none. Recover for fused+attachFailed; Retry/Show Here -> `actions.retryDecode`.
- Screenshot toast: rules pure in `SimulatorToastFullResolution` (which PNG saves: `simulator-picture.md`). Layout `ViewThatFits` wide, else compact with stacked buttons (never truncated). Saved file: `simulator-toast-saved` (value = path) + Reveal (any host: files are on this Mac).
- Device group (`SimulatorDeviceGroup`): device laid out UPRIGHT; rotation = `rotationEffect` + `scaleEffect` about centre, rect changes snap (AppKit frames can't ease). Always ONE `SimulatorFramedScreen` (never branch on `.zero`/attachment: a rebuild would reset ring/video view, touch layer, keyboard focus). Touch layer is laid OUTSIDE the device group (AppKit hit-tests ignore SwiftUI transforms) at `SimulatorHitMap.visibleScreenRect` and maps through `SimulatorHitMap` (pane -> zoom⁻¹ -> group⁻¹ -> fold unproject -> DISPLAYED normalised): one pure pipeline, the inverse of the drawing (`SimulatorSurfaceScene`).
- Fold: drawn screen from `SimulatorFold.target` (never ahead of a swap SpringBoard may not do). Inner screen drawn TWICE while inner (stationary half = picture + the one `simulator-frame`; moving half = accessibility-hidden mirror).

## Composer toolbar (#1071)

- One glass bubble: notice / failure / attachment strip, field (full width), then the toolbar row `+` · `ComposerToolbar` (settings chip, live status) · Stop · Send. Nothing of the composer sits outside the bubble (New Session's palette page too). `+`, Stop and Send are glass circles that never drop; Send is accent-tinted glass, dimmed (never hidden) while `ComposerState.canSend` is false; Stop shows while a turn runs, Send beside it only with text (`showsSendWhileBusy`).
- Narrowing: `ComposerToolbarLadder`, the first step whose row fits the width the buttons leave (`ViewThatFits`): ① the chip is compact (title + the non-default mode as `StatusBarModel.modeSymbol`; effort drops, full label in the tooltip and spoken) ② tasks badge hides ③ ring hides while context is normal. Ids never change across steps.
- `LiveStatus` (one gauge item, `status-usage`): normal = ring only; warning/critical = ring + percent in the level's tint, critical adds "Compact" and a capsule; a warning plan limit merges in (⚠ + `LimitChip.shortText`, spoken after the gauge's value); a critical limit (behind pace or in force) keeps its own chip `status-limit`, which the popover then anchors on. Tasks badge `tasks-chip` = running count only (none when nothing runs). The gauge item hides only when nothing is left to show.
- No queue text in the composer: the transcript's activity line shows the xcslot wait (#1073).

## Settings chip (#1072)

- One chip `composer-settings` (a11y label = full chip text, value = account in New Session + every setting + any problem): provider mark + model + effort/mode only where they differ from `StatusBarModel.Input.newSessionDefaults` (`AgentDefaultsPresentation.newSession`: project, else global/host/CLI; never New Session picks). Unknown default: effort hidden; mode hidden only if Claude `manual`. Warning glyph + help: refused model (#814) or unavailable provider; else help = New Session's per-field sources (#866). An empty host provider list warns of nothing.
- Menu = data (`SettingsMenu.nodes` -> `SettingsMenuNode`): account row (only with `ComposerAccountRow`: New Session; #900 passes one on a running session), `status-model` (+`status-model-other`), `status-effort`, `status-mode`; submenu badge = current value; mode badge = "Default" on the new-session default, else Claude's description. Account row: grouped by provider, "Set up <name>…" per unavailable one, `composer-add-account` (both open the host's agent settings).
- iOS (#1077): the chip opens `SettingsSheet` (not a menu; `SettingsSheetModel` over the same nodes), presented from the toolbar row so a ladder step keeps it: root rows push their list (ids = node ids, close `composer-settings-close`), `[.medium, .large]`, a pick pops to the root, spinner on its row, rows disabled while pending; `.setUp` closes it; footer only without the account row. A refused pick: the host passes `PickRefusal` (`AgentSurfaceView.pickRefusal`), the toolbar closes the sheet and alerts once it is gone (an alert can't present over it). The Mac passes none (window alert).
- Mac draws it as `NSMenu` (`SettingsNSMenu`), not SwiftUI `Menu` (no way to open one for ⌘⇧M): `SettingsMenuPresenter` behind the row's leading edge pops it per new `StatusBarState.menuRequests` of the same state (click, ⌘⇧M), from a run-loop callout. iOS: nested SwiftUI `Menu` until its sheet.
- ⌘⇧M: hidden button in `Composer`, bound on the field or the focused surface. ⇧⇥ in the field (`ComposerKey.backTab`, after Markdown outdent, not while disabled) = `nextCycledMode` (a step stored but never in force is passed on the next press, `StatusBarState.lastCycle`): never an unattended mode (`AgentSettings.isDangerous`: menu only); swallowed while a pick is in flight; no other mode = focus moves back. No menu entry for the cycle.

## Gauge menu (#935)

- Click on the context gauge = native `Menu`: header (`StatusBarModel.gaugeHeader`), Compact (sends `/compact` as a prompt), Clear (composer's `onClear` = `agent.clear`; "New Chat" for a provider that reports no slash commands, i.e. Codex), Usage & limits… (opens `UsagePopover`). Rules pure in `ContextMenuModel`: with a non-empty provider command list an item shows only if the list has it (empty list = not reported yet: shown).
- Mid-turn: `agent.clear` refuses `turnActive` on every provider and never interrupts, so Clear is disabled while a turn runs. Compact stays enabled: the daemon's prompt queue runs it after the turn (a queued row). Both disabled under any `ComposerDisabledReason`.
- Clear confirms (`StatusBarState.confirmsClear`), Compact doesn't. A refused or failed command shows `ActionToast` (`AgentSurfaceState.toast`, 8 s), never the composer's notice, so Retry never resends the typed text.

## Pending approvals (#941)
- Rows (both apps, #984): `PendingQuestionInsertion` appends `.pendingQuestion(PendingQuestion)` for questions, tool approvals (`Payload.request`, its call stays visible), spawn plans (`.spawn`, a `PendingSpawnPlan`, id `pending-spawn-<plan id>`, row keyed `cardKey`: a grown plan re-arms; every item listed; the summary is the agent's claim, worded so) and held messages (`.held`, `pending-held-<id>`), in that order; nothing is pinned over the composer. Views `PendingSpawnRow`/`PendingHeldRow`/`PendingToolApprovalRow` on `PendingApprovalCard`; words/ids pure in `PendingApprovalContent`. Spawn/held keys (⌘⌫/⌘↩) go to `PendingQuestionHost.shortcutOwner` (oldest spawn, else held; none while a request waits). The iOS sessions list's `SpawnApprovalCard` collapses after 5 items.
- Marks: `AgentSession.decisions` (`DecisionLog`, memory only, lost on restart): tool approvals by tool-use id; a held answer (after the daemon took it, `PendingQuestionHost.recordingHeld`) marks the newest open `session_send` call without a result; a spawn plan's answer marks nothing (#1069: its calls were answered at once). `DecisionMarkInsertion` (between `TodoCardInsertion` and `PendingQuestionInsertion`) sets `ToolRow.decision` on the newest 300 rows; `ToolLayout.Header.trailing` draws `DecisionMark.label`, red for Denied, also on a group member's line. `allowedAlways` has no producer yet (no "always" decision exists).

## Transcript search in the palette (#871)

- `TranscriptsPalettePlugin` ("In transcripts", async, after Files): `history.search` per host in scope, 10 hits at the root, 50 scoped. Dropped: `current == false` hits, sessions or agents the client doesn't know, repeats by conversation + position. Archived sessions say "Archived". Only terms under 3 characters: nothing at the root, a hint row scoped (once across hosts).
- Scopes: `transcripts` (⇥) and `transcripts-agent` (⌘F, `PaletteModel(scope:)`; ⌫/Esc widen to the root). `PaletteContext.scope` is set only for async searches; plugins with no async section in scope aren't asked.
- ⌘F = `search-transcript` command, `ShortcutScope.agentFocused` (elsewhere the key stays the terminal's or page's).
- A pick: `PaletteActions.openTranscript` shows the session, opens the agent tab (`WorkspaceActions.openAgentTab`; archived: only a tab already shown, layouts are frozen) then, only if it shows, calls `AgentSurfaceState.show` (`transcript-layout.md` Jump to a message).
- Rows with a `PaletteSnippet` draw it over the subtitle; `recordsUse: false` keeps them out of Recent. UI test `TranscriptSearchUITests`.

