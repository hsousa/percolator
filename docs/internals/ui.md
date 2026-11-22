# PercolatorUI internals

How-it-works and id lists for shared UI. Invariants: `packages/PercolatorUI/AGENTS.md`. Transcript, Markdown, composer, links, terminal and simulator picture have their own internals docs.

## Person approvals (#492)

- Rules pure in `PersonApproval/`: `PersonApprovalPresentation.choose` (active + eligible window, its host's oldest, presented one sticks, none if `unverified`); `PersonApprovalSheetModel` (Allow once/Deny, arms 1 s per appearance, Return = Deny); `PersonApprovalNotices.visibleHosts`.
- `PersonApprovalNotifier` (app-wide, every host) posts each hidden request once while pending (a reconnect replay posts again), removes on vanish or host visible; no actions, click = `NotificationClick.personApproval(host)`.

## Hosts and workspace (#434, #435)

- `HostStateModel` (copy takes the device word: `detail(device:)`), `HostButtonModel` (nil without hosts; unknown selection -> This Mac, else first host; `badgeCount` = other hosts' waiting + unread), `HostHeaderModel` (iOS title/subtitle). `Sidebar/SidebarRowInputs` = row content/account/respondable request for both apps.
- `WorkspacePresentation` (iOS): popover sections, shown tab per column, unseen reveals, row ops via Client `TabMove`/`TabClose`; `NewTabKind`, `SurfacePlaceholder`.

## Agent Markdown (summary; details `agent-markdown.md`)

- `AgentMarkdown` parses blocks for both the layout builder and the SwiftUI renderer (ADR 0009/0010: iOS transcript until #643, preview tabs): adjacent headings/paragraphs at one indent = ONE `Text`; each list item and quote = own `ProseRow`; code, table, rule, file image = own views.
- SwiftUI finished blocks via `MarkdownBlockCache.cached`; a miss = `PendingMarkdown` (off-main parse, skeleton) unless `markdownParsesOnMiss` (iOS stack); streaming via `StreamingMarkdown`.

## File links and image viewer (#477, #536)

- Finished text with a `fileRow` + `\.transcriptFiles` is rewritten to `percolator-file:` links/images (never streaming); each such image = an `.image` block -> `InlineFileImage` at fixed `InlineImageMetrics.thumbnailHeight` (the drawn slot too).
- Thumbnails `HostScope.transcriptThumbnails` keyed (session, row, path), failures uncached.
- Viewer = `ImageViewerSheet` from `TranscriptFiles.viewing` (`AgentSurfaceView` `.sheet`; Save… -> `TranscriptFiles.saved` quarantines).
- Ids: `image-viewer(-copy|-save|-open-sidebar|-close|-name|-failed)`, `inline-image-<path>`, `inline-image-unavailable`, `tool-picture-<tool>-<n>`.

## Sidebar geometry

- Full tree (#894): tile 26, `nameGap` 10 for tile → name AND glyph → title. Name x = `nameInset(projectLeading:)`; a session glyph starts `sessionGlyphIndent` (25) right of the tile's leading edge, its title at `sessionTextInset(projectLeading:)` (glyph + 10); `gutterCentre(textInset:)` = glyph centre. Measured via `SidebarLayoutAnchors`.
- Tree: trunk at `trunkX` (tile centre). `SidebarTrunkStub` = the header's bottom `headerVerticalPadding`, flush from the tile; each session row draws its piece (`SidebarTreeElbow`: ├ runs the full row, └ stops at `sessionElbowY` with a rounded corner). Title line is a fixed `sessionLineHeight` with `sessionRowVerticalPadding` above/below, so the elbow y is the same in every row (an approval part adds below). List rows get NO vertical inset (Mac `rowInsets`/`headerInsets` empty, iOS `ProjectTreeInsets`), else the trunk breaks between rows.
- Header trailing: `+` (room taken only while hovered/selected and with an `onNewSession`; iOS passes nil), then the collapsed rollup (`SidebarRollupStyle`: count + worst dot; wording "7 · 2 need you" in the leaf's `note` = tooltip + label). Session trailing order = `SidebarRowStyle.trailingItems` (slot, tasks).
- Collapse: per client (`ClientSceneState.collapsedProjectKeys`, dropped by `reconciled(withProjects:)`); a collapsed project lists no rows (`SidebarRow.rows`), quick switch skips it, showing one of its sessions expands it.

## Files preview tab (`Files/Preview/`, #476)

- All rules pure in `FilePreviewPresentation`: kind = magic bytes over extension, text by extension; placeholders `preview-placeholder-<reason>`; toolbar: Open in Default App only This Mac, not failed or gone (host `actions` decide the rest), Save… only remote, Reveal in Files only workspace-relative paths; `keptOffset`/`keptPage`.
- `FileTextView` shared with the Files tab (`idPrefix`). PDF = `PDFPreviewView` (+iOS twin) over `PDFPreviewCoordinator` (replaces the document only on new bytes, keeps the page); id set on the `PDFView`, never the wrapper. Image zoom = `SimulatorZoom` rules.

## Simulator zoom, overlay, toast (#292, #312, #392, #393)

- `SimulatorZoom`: scale relative to fit, about the area centre, then offset; clamped to the body at fit; applied outside the group; area `.clipped()`. Per tab, not saved, fit on device change.
- Scroll pans only while `pans`; ⌘-drag pans; zoom keys (⌘=/⌘-/⌘0) only while the picture has focus (⌘1-9 = session switch).
- Ids: toolbar ≥ `inlineZoomMinWidth` `simulator-zoom-out|fit|actual|in`, narrower one `simulator-zoom-menu` (items by title); hint `simulator-zoom-hint` (+`-close`) while `pans`.
- Overlay priority (`SimulatorOverlay.make`): unavailable > fused > notBooted > attachFailed (explicit `attachError`, never keyed off `attachment == nil`) > decodeFailed > elsewhere > connecting > noPicture > none. Recover for fused+attachFailed; Retry/Show Here -> `actions.retryDecode`.
- Screenshot toast: rules pure in `SimulatorToastFullResolution` (which PNG saves: `simulator-picture.md`). Layout `ViewThatFits` wide, else compact with stacked buttons (never truncated). Saved file: `simulator-toast-saved` (value = path) + Reveal (any host: files are on this Mac).
