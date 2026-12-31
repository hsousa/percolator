#if os(macOS)
import AppKit
import CoreText
import PercolatorProtocol

/// A custom-drawn row's cell (ADR 0014): places and draws a finished `RowLayout` (laid out off main), nothing else: no
/// hosting root, no measuring. Content sits in the conversation column (centred, `TranscriptColumn.horizontalPadding`
/// inside it). Colours resolve per `TextRole` at draw time. Besides drawing it
/// fetches its file images' thumbnails and reports clicks on its expansion toggle.
final class TranscriptDrawnCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-drawn-cell")

    /// A file image's thumbnail as the cell has it.
    typealias Thumbnail = TranscriptThumbnail

    private(set) var rowLayout: RowLayout?
    /// The row's expansion (the table's `TranscriptRowState`, per key of its folds or its one toggle).
    private(set) var expansion: Expansion = [:]
    /// The state the row had before a collapse: drawn until the row shrinks to its new height (a wipe).
    private var collapsingFrom: Expansion?
    /// Whether the row's own toggle is expanded (a thought, a prompt, a tool's header).
    var isExpanded: Bool { rowLayout?.isExpanded(in: expansion) ?? false }
    /// Thumbnails come from here (the surface's, `TranscriptTable.Input`); nil: images are unavailable. Other files
    /// load the shown row's thumbnails again through them.
    var files: TranscriptFiles? {
        didSet {
            guard files !== oldValue else { return }
            dropThumbnails()
            if let rowLayout { loadThumbnails(rowLayout) }
            needsDisplay = true
        }
    }
    /// A click on a toggle: its `TranscriptRowState` key and default.
    var onToggle: ((String, Bool) -> Void)?
    /// Opens a subagent's task (`TranscriptTable.Input.openTask`) by its key in `taskKeys`; nil: no Open in Tasks.
    var openTask: ((String) -> Void)? {
        didSet { placeSubviews() }
    }
    /// Opens the merge queue card's details (`TranscriptTable.Input.openLanding`); nil: no Details.
    var openLanding: ((LandingSummary) -> Void)? {
        didSet { placeSubviews() }
    }
    /// Archive Session on the row it names (`TranscriptTableCoordinator.landingArchive`); nil: on none.
    var archiveLanding: LandingArchive? {
        didSet { if archiveLanding != nil || oldValue != nil { placeSubviews() } }
    }
    /// Opens the Diff tab on a diff block's file (`TranscriptTable.Input.diffOpener`); nil: no Open in Diff Tab.
    var openDiff: ((String) -> Void)? {
        didSet { placeSubviews() }
    }
    /// Fetches a call's left-out output again (#1704); nil: no Retry on such a step.
    var loadOutput: ((String) -> Void)? {
        didSet { placeSubviews() }
    }
    /// Task keys by tool call (`TranscriptTable.Input.taskKeys`).
    var taskKeys: [String: String] = [:] {
        didSet { if taskKeys != oldValue { placeSubviews() } }
    }
    /// The commands a prompt tints (`TranscriptTable.Input.commands`).
    var commands = KnownCommands() {
        didSet { if commands != oldValue { needsDisplay = true } }
    }
    /// Resends the last prompt (an exit row's Retry); nil: no Retry shows.
    var retry: (() -> Void)? {
        didSet { placeSubviews() }
    }
    /// Attachment thumbnails and previews (`TranscriptTable.Input`); nil: tiles show icons and open nothing.
    var attachments: TranscriptAttachments? {
        didSet {
            guard attachments !== oldValue else { return }
            placeSubviews()
        }
    }
    /// Asked once per row the cell starts showing that fades in (`RowLayout.fadesIn`): true = its first appearance
    /// (`TranscriptRowState.markEntered`), so it fades in.
    var onEnter: ((String) -> Bool)?
    /// Reduce Motion (the table's): no fade-in, a still spinner, streamed text at once.
    var reduceMotion = false {
        didSet {
            if reduceMotion { stopReveal() }
            // The spinners and the compacting bar follow the setting at once, not at the next layout.
            if oldValue != reduceMotion, rowLayout != nil { placeSubviews() }
        }
    }
    /// Streamed chunks fade in (#233; the table's `Input.revealsStreaming`, off under `-UITesting`).
    var revealsStreaming = true {
        didSet { if !revealsStreaming { stopReveal() } }
    }
    /// The streamed text's fade (#233), and when it is now (`revealClock`, tests inject one).
    var reveal = StreamingReveal()
    var revealClock: any Clock<Duration> = ContinuousClock() {
        didSet { revealNow = MotionTime.elapsed(on: revealClock) }
    }
    lazy var revealNow: () -> Duration = MotionTime.elapsed(on: revealClock)
    /// The next row shown entered live (inserted into a pinned, following table, not loaded history): a large reply
    /// sweeps in, a sent prompt springs in (#856). Spent by that show.
    var entersLive = false
    /// Redraws the fading band each frame while one fades.
    var revealLink: CADisplayLink?
    /// Now, for the activity row's ticking time (tests set it).
    var now: () -> Date = Date.init
    /// Where a code block's Copy and Copy Link write (`TranscriptTable.Input.messageActionContext`).
    var pasteboard: MessagePasteboard = .system
    /// Opens a clicked link, with whether ⌘ was held (#739: `LinkOpener` through the table); nil: links are no press.
    var openLink: ((URL, _ commandDown: Bool) -> Void)?
    /// The row's message actions, asked when they show (context menu, accessibility actions); nil: not a message row.
    var messageActions: (() -> [MessageAction])?
    /// The message's send date (`MessageTarget.sentAt`): its regions read it as custom content ("Sent", as the hosted
    /// `MessageChrome`'s), on a message row only.
    var sentAt: Date?
    /// What the table overlay's strip of this row shows (#739): the cell carries it as accessibility elements
    /// (`stripElement`), where XCUITest and VoiceOver reach it.
    var stripReport: MessageStripReport? {
        didSet { if stripReport != oldValue { invalidateAccessibilityChildren() } }
    }
    /// The strip's element (`message-toolbar-<row>`) on a message row, kept for reuse.
    var stripElement: StripElement?
    /// The Copy confirmation's clock (tests inject one).
    var flashClock: any Clock<Duration> = ContinuousClock() {
        didSet { copyButtons.forEach { $0.clock = flashClock } }
    }
    /// Horizontal clip views, one per shown `ClipSlot` (#737), kept for reuse.
    private(set) var clipViews: [TranscriptClipView] = []
    /// Code blocks' Copy buttons, one per shown slot, kept for reuse.
    private(set) var copyButtons: [TranscriptCopyCodeButton] = []
    /// The native views a row may carry, made the first time a row needs one: Retry, the activity spinner, the tiles.
    private(set) var retryButton: NSButton?
    /// Spinners: a running tool's (several in a subagent), a task's.
    private(set) var spinners: [GlyphSpinnerNSView] = []
    var spinner: GlyphSpinnerNSView? { spinners.first { !$0.isHidden } }
    /// The activity row's rising bubbles (#654), made the first time a row needs it.
    private(set) var bubbleMark: BubbleMarkNSView?
    /// The activity row's word and time (#654), made the first time a row needs it.
    private(set) var activityWords: ActivityWordsNSView?
    /// The compacting card's indeterminate bar (#910), the cell's own view like the spinners.
    private(set) var progressBars: [CompactionBarNSView] = []
    var progressBar: CompactionBarNSView? { progressBars.first { !$0.isHidden } }
    private(set) var openTaskButton: NSButton?
    private(set) var landingButton: NSButton?
    private(set) var archiveButton: NSButton?
    private(set) var attachmentRow: TranscriptAttachmentRowView?
    private var elapsedTimer: Timer?
    /// The shown row started a fade-in when it appeared.
    private(set) var fadingIn = false
    /// The shown row fades in once the cell is in a window.
    private var pendingFade = false
    /// The shown row springs in (#856, `PromptSpring`) once the cell is in a window; `isSpringing` once it did.
    private var pendingSpring = false
    private(set) var isSpringing = false
    /// The transform the last spring started from (tests read it: the animation itself is gone once it settles).
    private(set) var springStart: CATransform3D?
    /// The rows the region elements were made for: layout passes update them in place (VoiceOver keeps its focus).
    var regionsFor: (id: String, version: Int)?
    var regionElements: [NSAccessibilityElement] = []
    /// The row changed since its elements were built (#787): they are built when accessibility asks
    /// (`buildAccessibilityChildrenIfNeeded`), never at placement.
    var accessibilityStale = true
    /// How many times the elements were built (tests: a row nobody reads builds none).
    var accessibilityBuilds = 0
    /// Posts an accessibility notification (tests record it).
    var postAccessibility: (Any, NSAccessibility.Notification) -> Void = { NSAccessibility.post(element: $0, notification: $1) }
    private var thumbnails: [String: Thumbnail] = [:]
    private var thumbnailLoads: [String: Task<Void, Never>] = [:]
    /// What the mouse went down on: released on it, it acts.
    var pressed: Press?
    /// The selection drawn in this row (#740): the table's (`selectionController`) for this row, else the cell's own.
    var selection: TranscriptSelection? {
        didSet { if selection != oldValue { selectionDidChange() } }
    }
    /// The table's selection, which outlives the cell; nil: the cell keeps its own (tests).
    weak var selectionController: TranscriptSelectionController?
    /// A drag selecting text: what the click selected, and by what it grows.
    var selectionDrag: (anchor: TranscriptSelection, granularity: SelectionGranularity)?
    /// Set while the cell makes itself first responder: it takes focus only for a selection, never on a click.
    var takingFocus = false
    /// The toolbar button the keyboard focuses on this row (#200), its action id; nil: none.
    var keyboardAction: String?
    /// Whether Full Keyboard Access is on (the table's): a message row is a key view then (#200).
    var fullKeyboardAccess: () -> Bool = { false }
    /// The keyboard focus moved on this row's toolbar: its row id and the focused action (nil: none any more).
    var onKeyboardFocus: ((_ rowID: String, _ actionID: String?) -> Void)?
    /// Tab past the row's last button (`forward`) or Shift-Tab past its first (`outOfTable`: ⌃⇥ or ⌃⇧⇥ from any): the
    /// table moves focus on.
    var onKeyboardLeave: ((_ cell: TranscriptDrawnCell, _ forward: Bool, _ outOfTable: Bool) -> Void)?
    /// Set while the table hands this row the keyboard's focus: Tab (`true`) or Shift-Tab brought it.
    var keyboardEntry: Bool?
    /// Disclosure chevrons, one per toggle that has one: own views, so their turns animate (`frameCenterRotation`).
    private var chevrons: [NSImageView] = []
    /// Where each chevron sits (unturned) and the key it shows.
    private var placedChevrons: [(key: String, rect: CGRect)] = []
    /// Whether the last chevron turn animated.
    private(set) var chevronAnimated = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseIdentifier
        clipsToBounds = true
        // A group of its regions (#741), each with its links.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        thumbnailLoads.values.forEach { $0.cancel() }
        elapsedTimer?.invalidate()
        revealLink?.invalidate()
    }

    override var isFlipped: Bool { true }

    /// Shows `layout`, `expanded` or not (`animated`: the chevron turns over `Motion.toggleDuration`). Reuse is a swap of
    /// layouts; another row's drops the thumbnails (and the loads) of the last one.
    func show(_ layout: RowLayout, expanded: Bool = false, animated: Bool = false) {
        show(layout, expansion: layout.collapsedHeight == nil ? [:] : [layout.expansionID: expanded], animated: animated)
    }

    /// Shows `layout` in `expansion` (a key absent: its default). A collapse keeps drawing the previous state until the
    /// row is down to its new height.
    func show(_ layout: RowLayout, expansion: Expansion, animated: Bool = false) {
        let expansion = layout.expansion { key, defaultValue in expansion[key] ?? defaultValue }
        guard layout.id != rowLayout?.id || layout.version != rowLayout?.version || layout.context != rowLayout?.context
            || expansion != self.expansion else { return }
        let newRow = layout.id != rowLayout?.id
        let newWidth = layout.context.width != rowLayout?.context.width
        if newRow {
            dropThumbnails()
            copyButtons.forEach { $0.resetFlash() }
            selectionDrag = nil
            // Another row: the last row's toolbar loses the keyboard's focus (#200).
            focusKeyboard(nil)
        }
        let landing = revealLanding(of: layout, expansion: expansion, newRow: newRow)
        let springs = newRow && entersLive && layout.springsIn
        entersLive = false
        let turned = newRow ? [] : Set(expansion.keys.filter { expansion[$0] != self.expansion[$0] })
        if !newRow, !turned.isEmpty, layout.height(expansion) < layout.height(self.expansion) - 0.5 {
            collapsingFrom = collapsingFrom ?? self.expansion
        } else if newRow || !turned.isEmpty {
            collapsingFrom = nil
        }
        rowLayout = layout
        self.expansion = expansion
        if newWidth || stretch != nil { (superview as? TranscriptTableRowView)?.fitCell() }
        // Another row: its own selection (the table's), never the last row's.
        if newRow { selection = selectionController?.selection(in: layout.id) }
        updateAccessibility()
        placeChevrons(turned: animated ? turned : [])
        placeSubviews()
        updateElapsedTimer()
        loadThumbnails(layout)
        if newRow { fadeInIfEntering(layout) }
        if newRow { springInIfEntering(springs) }
        landReveal(landing)
        needsDisplay = true
    }

    /// The table's `agentEpoch` when this cell last took a row: a cell from before a retarget forgets its row first.
    var agentEpoch = 0

    /// The table shows another agent (ADR 0016): the next row shown is another row even under the same id (thumbnails,
    /// Copy flash, selection drag and code scroll offsets start over).
    func forgetRow() {
        focusKeyboard(nil)
        rowLayout = nil
        stopReveal()
        clipViews.forEach { $0.forgetRow() }
    }

    /// A row that fades in (a queued prompt) shown for the first time: from clear to opaque over `Motion.toggleDuration`.
    private func fadeInIfEntering(_ layout: RowLayout) {
        layer?.removeAnimation(forKey: "opacity")
        alphaValue = 1
        fadingIn = false
        pendingFade = layout.fadesIn
        startPendingFade()
    }

    /// A sent prompt entering live (`PromptSpring`); a row shown anew otherwise ends any spring of the last one.
    private func springInIfEntering(_ springs: Bool) {
        layer?.removeAnimation(forKey: PromptSpring.animationKey)
        isSpringing = false
        pendingSpring = springs
        startPendingSpring()
    }

    private func startPendingSpring() {
        guard pendingSpring, window != nil else { return }
        wantsLayer = true
        guard let layer else { return }
        pendingSpring = false
        guard revealsStreaming, !reduceMotion else { return }
        isSpringing = true
        // A layer's transform acts in its superlayer's orientation, never the view's `isFlipped` (the table's row view is
        // flipped, its layer is not) nor the layer's own flip (that only maps its content in): the corner and the way
        // down follow the superlayer (#925).
        let flipped = layer.superlayer?.isGeometryFlipped ?? false
        springStart = PromptSpring.start(bounds: layer.bounds, flipped: flipped)
        layer.add(PromptSpring.animation(bounds: layer.bounds, flipped: flipped), forKey: PromptSpring.animationKey)
    }

    /// The fade waits for a window: a cell made for the table isn't in one yet (an animation there would end at once,
    /// spending the row's one entrance).
    private func startPendingFade() {
        guard pendingFade, window != nil, let id = rowLayout?.id else { return }
        pendingFade = false
        guard onEnter?(id) == true, !reduceMotion else { return }
        fadingIn = true
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.toggleDuration(reduceMotion: false)
            animator().alphaValue = 1
        }
    }

    // MARK: Native subviews

    /// The decorations of the pieces drawn now (the row's expansion state), with their pieces' origins as drawn.
    func shownDecorations() -> [(PieceLayout.Decoration, RowLayout.PlacedPiece)] {
        guard let rowLayout else { return [] }
        let geometry = self.geometry
        return rowLayout.pieces.filter(isShown).flatMap { placed in
            placed.layout.decorations.map { ($0, placed.offsetBy(CGPoint(x: 0, y: geometry.y(placed.origin.y) - placed.origin.y))) }
        }
    }

    /// The state drawn now: the row's, or while a collapse shrinks the row the state before it.
    var shownExpansion: Expansion {
        guard let collapsingFrom, let rowLayout,
              Double(bounds.height) - gapBelow > rowLayout.height(expansion) + 0.5 else { return expansion }
        return collapsingFrom
    }

    /// The row's gap under the layout (#1338), inside this cell: the row view's.
    var gapBelow: Double { (superview as? TranscriptTableRowView)?.gap ?? 0 }

    /// Where the row's all-open positions draw in the shown state.
    var geometry: FoldGeometry { FoldGeometry(folds: rowLayout?.folds ?? [], expansion: shownExpansion) }

    /// Whether a piece draws in the row's current state (expanded-only and collapsed-only pieces swap once the row is
    /// back at its collapsed height: a collapse wipes the expanded pieces first); a folded-away piece doesn't.
    func isShown(_ piece: RowLayout.PlacedPiece) -> Bool {
        guard let rowLayout else { return false }
        return TranscriptRowPainter.isShown(piece, in: rowLayout, expansion: shownExpansion)
    }

    /// Retry, the spinners, Open in Tasks and the tiles where the layout put them (hidden when it has none, Retry also
    /// without `retry`, Open in Tasks without `openTask` or a task for the call).
    func placeSubviews() {
        let placement = rowLayout.map {
            TranscriptCellPlacement.make($0, expansion: shownExpansion, width: Double(bounds.width), actions: .init(
                retry: retry != nil, openTask: openTask != nil, openLanding: openLanding != nil,
                archivesLanding: archiveLanding?.row, taskKeys: taskKeys, openDiff: openDiff != nil,
                loadOutput: loadOutput != nil))
        } ?? TranscriptCellPlacement()
        let spinnerRects = placement.spinners, barRects = placement.bars
        placeToolTips(placement.toolTips.map { ($0.rect, $0.value) })
        placeOpenDiffs(placement.openDiffs.map { ($0.rect, $0.value) })
        placeLoadOutputs(placement.loadOutputs)
        placeOpenTask(placement.openTask.map { ($0.rect, $0.value) })
        placeLanding(placement.landing)
        placeArchive(placement.archive)
        if let retryRect = placement.retry {
            let button = retryButton ?? {
                let button = TranscriptCellButton(title: String(localized: "Retry", bundle: .module), target: self,
                                      action: #selector(retryPressed))
                button.bezelStyle = .push
                button.setAccessibilityIdentifier("agent-retry")
                addSubview(button)
                retryButton = button
                return button
            }()
            button.isHidden = false
            button.sizeToFit()
            let size = button.frame.size
            button.frame = CGRect(x: retryRect.maxX - size.width, y: retryRect.midY - size.height / 2,
                                  width: size.width, height: size.height)
        } else {
            retryButton?.isHidden = true
        }
        while spinners.count < spinnerRects.count {
            let view = GlyphSpinnerNSView()
            view.setAccessibilityElement(false)
            addSubview(view)
            spinners.append(view)
        }
        var color = NSColor.secondaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.secondaryLabelColor.cgColor }
        for (index, view) in spinners.enumerated() {
            guard index < spinnerRects.count else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = spinnerRects[index]
            view.arc.update(color: color, reduceMotion: reduceMotion)
        }
        if let rect = placement.bubbles.first {
            let view = bubbleMark ?? {
                let view = BubbleMarkNSView()
                view.setAccessibilityElement(false)
                addSubview(view)
                bubbleMark = view
                return view
            }()
            var brand = TranscriptPalette.appKit()(.brand)
            effectiveAppearance.performAsCurrentDrawingAppearance { brand = TranscriptPalette.appKit()(.brand) }
            view.isHidden = false
            view.frame = rect
            view.mark.update(color: brand, reduceMotion: reduceMotion)
        } else {
            bubbleMark?.isHidden = true
        }
        if let words = placement.activityWords {
            let view = activityWords ?? {
                let view = ActivityWordsNSView()
                addSubview(view)
                activityWords = view
                return view
            }()
            view.now = { [weak self] in self?.now() ?? Date() }
            view.reduceMotion = reduceMotion
            view.isHidden = false
            view.frame = words.rect
            view.slot = words.slot
            view.needsDisplay = true  // the colours follow the appearance
        } else {
            activityWords?.isHidden = true
            activityWords?.slot = nil
        }
        while progressBars.count < barRects.count {
            let view = CompactionBarNSView()
            view.setAccessibilityElement(false)
            addSubview(view)
            progressBars.append(view)
        }
        for (index, view) in progressBars.enumerated() {
            guard index < barRects.count else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = barRects[index]
            view.update(reduceMotion: reduceMotion)
        }
        if let tiles = placement.tiles {
            let (slot, rect, opacity) = (tiles.slot, tiles.rect, tiles.opacity)
            let row = attachmentRow ?? {
                let row = TranscriptAttachmentRowView()
                addSubview(row)
                attachmentRow = row
                return row
            }()
            row.isHidden = false
            row.frame = rect
            row.alphaValue = opacity
            row.show(slot, source: attachments)
        } else {
            attachmentRow?.hide()
        }
        placeClips(Array(zip(placement.clips, placement.clipRects)))
        placeCopies(placement.copies.map { ($0.rect, $0.value) })
        updateStretchParts()
        updateClipHighlights()
        rowLinks = rowLayout.map { TranscriptRowLinks.shown($0, expansion: shownExpansion, width: Double(bounds.width)) } ?? []
        invalidateAccessibilityChildren()
        window?.invalidateCursorRects(for: self)
    }

    /// A clip view per slot (made on first need, the rest hidden), in layout order.
    private func placeClips(_ clips: [(ClipSlot, CGRect)]) {
        while clipViews.count < clips.count {
            let view = TranscriptClipView()
            addSubview(view)
            clipViews.append(view)
        }
        for (index, view) in clipViews.enumerated() {
            guard index < clips.count, let id = rowLayout?.id else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = clips[index].1
            view.show(clips[index].0, rowID: id)
        }
    }

    /// A Copy per code block, its code the block's.
    private func placeCopies(_ copies: [(CGRect, String)]) {
        while copyButtons.count < copies.count {
            let button = TranscriptCopyCodeButton(clock: flashClock)
            button.onCopy = { [weak self] code in self?.pasteboard.setString(code) }
            addSubview(button)
            copyButtons.append(button)
        }
        for (index, button) in copyButtons.enumerated() {
            guard index < copies.count else {
                button.isHidden = true
                button.resetFlash()
                continue
            }
            button.isHidden = false
            button.frame = copies[index].0
            button.code = copies[index].1
        }
    }

    /// The files each shown Open in Diff Tab button opens, by index.
    private(set) var openDiffButtons: [TranscriptCellButton] = []
    private var openDiffPaths: [String] = []

    /// An Open in Diff Tab per diff block under the session's folder (#851), its file the block's.
    private func placeOpenDiffs(_ opens: [(CGRect, String)]) {
        while openDiffButtons.count < opens.count {
            let title = String(localized: "Open in Diff Tab", bundle: .module)
            let button = TranscriptCellButton(title: "", target: self, action: #selector(openDiffPressed(_:)))
            button.isBordered = false
            button.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = title
            button.setAccessibilityRole(.button)  // an unbordered image button reads AXUnknown otherwise
            button.setAccessibilityLabel(title)
            button.setAccessibilityIdentifier("diff-block-open")
            addSubview(button)
            openDiffButtons.append(button)
        }
        openDiffPaths = opens.map(\.1)
        for (index, button) in openDiffButtons.enumerated() {
            guard index < opens.count else {
                button.isHidden = true
                continue
            }
            button.isHidden = false
            button.tag = index
            button.frame = opens[index].0
        }
    }

    @objc private func openDiffPressed(_ sender: NSButton) {
        guard openDiffPaths.indices.contains(sender.tag) else { return }
        openDiff?(openDiffPaths[sender.tag])
    }

    /// The calls each shown output Retry fetches again, by index.
    private(set) var loadOutputButtons: [TranscriptCellButton] = []
    private var loadOutputTools: [String] = []

    private func placeLoadOutputs(_ loads: [TranscriptCellPlacement.Keyed]) {
        while loadOutputButtons.count < loads.count {
            let button = TranscriptCellButton(title: String(localized: "Retry", bundle: .module), target: self,
                                              action: #selector(loadOutputPressed(_:)))
            button.controlSize = .small
            button.setAccessibilityIdentifier("tool-output-retry")
            addSubview(button)
            loadOutputButtons.append(button)
        }
        loadOutputTools = loads.map(\.value)
        for (index, button) in loadOutputButtons.enumerated() {
            button.isHidden = index >= loads.count
            guard index < loads.count else { continue }
            button.tag = index
            button.frame = loads[index].rect
        }
    }

    @objc private func loadOutputPressed(_ sender: NSButton) {
        guard loadOutputTools.indices.contains(sender.tag) else { return }
        loadOutput?(loadOutputTools[sender.tag])
    }

    @objc private func retryPressed() { retry?() }

    /// The task key Open in Tasks opens.
    private(set) var openTaskKey: String?

    private func placeOpenTask(_ placement: (CGRect, String)?) {
        guard let (rect, key) = placement else {
            openTaskButton?.isHidden = true
            openTaskKey = nil
            return
        }
        let button = openTaskButton ?? {
            let button = TranscriptCellButton(title: String(localized: "Open in Tasks", bundle: .module), target: self,
                                  action: #selector(openTaskPressed))
            button.isBordered = false
            button.contentTintColor = .controlAccentColor
            button.font = .preferredFont(forTextStyle: .caption1)
            button.setAccessibilityIdentifier("open-in-tasks")
            addSubview(button)
            openTaskButton = button
            return button
        }()
        openTaskKey = key
        button.isHidden = false
        button.sizeToFit()
        button.frame = CGRect(x: rect.minX, y: rect.midY - button.frame.height / 2, width: button.frame.width,
                              height: button.frame.height)
    }

    @objc private func openTaskPressed() {
        if let openTaskKey { openTask?(openTaskKey) }
    }

    /// What Details opens.
    private var landing: LandingSummary?

    private func placeLanding(_ placement: TranscriptCellPlacement.Landing?) {
        landing = placement?.summary
        guard let placement else {
            landingButton?.isHidden = true
            return
        }
        let button = landingButton ?? {
            let button = TranscriptCellButton(title: String(localized: "Details", bundle: .module), target: self, action: #selector(landingPressed))
            button.bezelStyle = .push
            button.setAccessibilityIdentifier("landing-details")
            addSubview(button)
            landingButton = button
            return button
        }()
        button.isHidden = false
        button.sizeToFit()
        button.frame = CGRect(x: placement.rect.minX, y: placement.rect.midY - button.frame.height / 2, width: button.frame.width,
                              height: button.frame.height)
    }

    @objc private func landingPressed() {
        if let landing { openLanding?(landing) }
    }

    /// The card's Archive Session (#1632), at its trailing edge. No key equivalent: the card comes by itself, maybe mid-typing.
    private func placeArchive(_ placement: TranscriptCellPlacement.Archive?) {
        guard let placement else {
            archiveButton?.isHidden = true
            return
        }
        let button = archiveButton ?? {
            let button = TranscriptCellButton(
                title: String(localized: "Archive Session", bundle: .module), target: self, action: #selector(archivePressed))
            button.bezelStyle = .push
            button.setAccessibilityIdentifier("landing-archive")
            addSubview(button)
            archiveButton = button
            return button
        }()
        button.isHidden = false
        button.bezelColor = placement.isProminent ? .controlAccentColor : nil
        button.tintProminence = placement.isProminent ? .primary : .automatic
        button.sizeToFit()
        button.frame = CGRect(x: placement.rect.maxX - button.frame.width, y: placement.rect.midY - button.frame.height / 2,
                              width: button.frame.width, height: button.frame.height)
    }

    @objc private func archivePressed() { archiveLanding?.perform() }

    /// Retry's, Details', Archive Session's and Open in Tasks' button: drawn and pressed (VoiceOver, keyboard) natively, but its clicks are the
    /// cell's (`Press.retry`, `.landing`, `.archiveLanding`, `.openTask`), as Copy's: one press path for every click in a drawn row (#765).
    final class TranscriptCellButton: NSButton {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    // MARK: Tooltips

    /// The layout's tooltip rects as registered (`placeToolTips`), each with its text.
    private(set) var toolTips: [(rect: CGRect, text: String, tag: NSView.ToolTipTag)] = []

    private func placeToolTips(_ wanted: [(CGRect, String)]) {
        guard !wanted.elementsEqual(toolTips, by: { $0.0 == $1.rect && $0.1 == $1.text }) else { return }
        toolTips.forEach { removeToolTip($0.tag) }
        toolTips = wanted.map { ($0.0, $0.1, addToolTip($0.0, owner: self, userData: nil)) }
    }

    // MARK: Elapsed time

    /// The activity row's time slot, if the row has one.
    var elapsedSlot: ElapsedSlot? {
        shownDecorations().lazy.compactMap { if case .elapsed(let slot) = $0.0 { slot } else { nil } }.first
    }

    /// What the time slot shows now (nil: under `TurnActivityRules.elapsedThreshold`, or no slot).
    var elapsedText: String? { elapsedSlot.flatMap { TurnActivityRules.elapsed(since: $0.start, now: now()) } }

    /// The activity row's words slot (#654), if the row has one.
    var activityWordsSlot: ActivityWordsSlot? {
        shownDecorations().lazy.compactMap { if case .activityWords(let slot) = $0.0 { slot } else { nil } }.first
    }

    /// When what ticks began: the compacting card's time or the activity row's turn (nil: nothing ticks).
    private var tickingStart: Date? { elapsedSlot?.start ?? activityWordsSlot?.start }

    /// Once a second from the turn's start (the seconds change on the second) while the row shows a ticking slot in a
    /// window; only the slot redraws, nothing lays out.
    private func updateElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        guard let start = tickingStart, window != nil else { return }
        let fraction = now().timeIntervalSince(start).truncatingRemainder(dividingBy: 1)
        let timer = Timer(fire: now().addingTimeInterval(1 - max(fraction, 0)), interval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickElapsed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    /// Redraws the ticking slot (the timer's tick): the compacting card's time, or the activity row's words view.
    func tickElapsed() {
        if activityWordsSlot != nil {
            activityWords?.tick()
            return
        }
        guard let slot = elapsedSlot else { return }
        let piece = rowLayout?.pieces.first { $0.layout.decorations.contains(.elapsed(slot)) }
        setNeedsDisplay(Self.elapsedDirtyRect(slot, piece: piece.map { CGPoint(x: Double($0.origin.x), y: Double($0.origin.y)) } ?? .zero,
                                              contentX: Self.contentX(width: Double(bounds.width)), bounds: bounds))
    }

    /// What a tick redraws: from the time's left edge to the cell's right edge, from the piece's top down. A right-aligned
    /// time (the live line's, #1337) ends at `slot.x` and grows leftwards, so it redraws the whole line's width.
    static func elapsedDirtyRect(_ slot: ElapsedSlot, piece: CGPoint, contentX: Double, bounds: CGRect) -> CGRect {
        let left = slot.rightAligned ? contentX : contentX + piece.x + slot.x
        return CGRect(x: left, y: piece.y, width: max(Double(bounds.width) - left, 0), height: max(Double(bounds.height) - piece.y, 0))
    }

    var isTicking: Bool { elapsedTimer?.isValid == true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateElapsedTimer()
        startPendingFade()
        startPendingSpring()
        if window == nil { stopReveal() } else { updateRevealLink() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        placeSubviews()  // the spinner's colour resolves per appearance
    }

    /// The expanded-only pieces draw: expanded, or collapsing while the row is still taller than collapsed (the row
    /// shrinks over them, clipped: a wipe, never a blank that shrinks).
    var drawsExpandedPieces: Bool {
        guard let rowLayout else { return false }
        return TranscriptRowPainter.drawsExpandedPieces(rowLayout, expansion: shownExpansion)
    }

    /// In a table's row the frame set is the row's bounds, by `fitCell` or by the table as it resizes its column: placed at
    /// once, or a divider drag would stretch the cell and shrink it back, drawing it again each time.
    override var frame: NSRect {
        get { super.frame }
        set {
            guard let row = superview as? TranscriptTableRowView else {
                super.frame = newValue
                return
            }
            super.frame = row.place(self, in: newValue)
            stretch = row.stretch(of: self, in: newValue)
            // Moved with nothing stretched (a centred column): its boxes go along.
            if stretch != nil, let stretchBoxes, stretchBoxes.frame != super.frame { stretchBoxes.frame = super.frame }
        }
    }

    /// During a divider drag, how much wider than laid out its boxes are, placed by the cell (`placeStretched`); nil: drawn.
    var stretch: Double? {
        didSet {
            guard stretch != oldValue else { return }
            guard (stretch == nil) != (oldValue == nil) else { return placeStretched() }
            // Copy and the clip views go back to their places, or leave them.
            placeSubviews()
            needsDisplay = true
        }
    }
    var stretchParts: TranscriptResizeSteps.Parts?
    var stretchBoxes: TranscriptStretchBoxes?
    var stretchSymbols: [NSImageView] = []

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        // Another row's cell starts whole: `fitCell` splits it there.
        if newSuperview !== superview { stretch = nil }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let collapsing = collapsingFrom != nil && newSize.height < frame.height
        let shownBefore = shownExpansion
        super.setFrameSize(newSize)
        if collapsing { needsDisplay = true }
        // A collapse that reached its height swaps to the collapsed state (pieces, tiles, chevrons, regions).
        if shownBefore != shownExpansion {
            collapsingFrom = nil
            placeChevrons(turned: [])
            placeSubviews()
            needsDisplay = true
        }
    }

    // MARK: Thumbnails

    /// The thumbnail of the image at `path` in the shown row; nil: none (not this row's).
    func thumbnail(for path: String) -> Thumbnail? { thumbnails[path] }

    private func loadThumbnails(_ layout: RowLayout) {
        for case .image(let slot) in layout.pieces.flatMap(\.layout.decorations) {
            let key = slot.path ?? ""
            guard thumbnails[key] == nil else { continue }
            guard let path = slot.path, let files else {
                thumbnails[key] = .unavailable
                continue
            }
            if let cached = files.thumbnails.cached(.init(session: files.session, row: layout.id, path: path)) {
                thumbnails[key] = .image(cached)
                continue
            }
            thumbnails[key] = .loading
            let row = layout.id
            thumbnailLoads[key] = Task { [weak self] in
                let image = await files.thumbnail(row: row, path: path)
                // A reused cell (another row, other files) never takes the old load's picture.
                guard let self, !Task.isCancelled, self.rowLayout?.id == row, self.files === files else { return }
                self.thumbnailLoads[key] = nil
                self.thumbnails[key] = image.map(Thumbnail.image) ?? .unavailable
                self.needsDisplay = true
                // Loaded: the image's button; unreadable: its note.
                self.invalidateAccessibilityChildren()
            }
        }
    }

    /// Loads running now.
    var pendingThumbnailLoads: Int { thumbnailLoads.count }

    private func dropThumbnails() {
        thumbnailLoads.values.forEach { $0.cancel() }
        thumbnailLoads.removeAll()
        thumbnails.removeAll()
    }

    // MARK: Chevron

    /// The first chevron's turn in degrees (90 = pointing down); nil: the row has none.
    var chevronAngle: Double? { chevronAngle(at: 0) }

    /// The `index`th shown chevron's turn; nil: none there.
    func chevronAngle(at index: Int) -> Double? {
        guard index < placedChevrons.count else { return nil }
        return isExpanded(placedChevrons[index].key) ? 90 : 0
    }

    /// The chevrons shown now (unturned, in the cell) with their keys: the one-toggle row's, then each fold's not
    /// folded away.
    private var chevronPlacements: [(key: String, rect: CGRect)] {
        guard let rowLayout else { return [] }
        return TranscriptCellPlacement.chevrons(rowLayout, expansion: shownExpansion, x: Self.contentX(width: Double(bounds.width)))
            .map { ($0.value, $0.rect) }
    }

    /// Places the chevrons, turning those of `turned` keys animated.
    private func placeChevrons(turned: Set<String>) {
        let placements = chevronPlacements
        while chevrons.count < placements.count {
            let view = NSImageView()
            view.imageScaling = .scaleNone
            view.setAccessibilityElement(false)
            addSubview(view)
            chevrons.append(view)
        }
        chevronAnimated = false
        for (index, view) in chevrons.enumerated() {
            guard index < placements.count else {
                view.isHidden = true
                continue
            }
            let (key, rect) = placements[index]
            view.isHidden = false
            view.image = AppKitTranscriptSymbols.symbol("chevron.right", size: rect.height, color: .secondaryLabelColor,
                                                        weight: .semibold)
            view.frameCenterRotation = 0
            view.frame = rect
            // Clockwise on screen in this flipped view, as SwiftUI's `rotationEffect(.degrees(90))`.
            let expanded = isExpanded(key)
            let angle: CGFloat = expanded ? 90 : 0
            if turned.contains(key) {
                chevronAnimated = true
                view.frameCenterRotation = expanded ? 0 : 90
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Motion.toggleDuration(reduceMotion: false)
                    view.animator().frameCenterRotation = angle
                }
            } else {
                view.frameCenterRotation = angle
            }
        }
        placedChevrons = placements
    }

    override func layout() {
        super.layout()
        // Only moved chevrons (a new width) are placed again: a height change mid-animation leaves their turns alone.
        let placements = chevronPlacements
        if placements.map(\.rect) != placedChevrons.map(\.rect) || placements.map(\.key) != placedChevrons.map(\.key) {
            placeChevrons(turned: [])
        }
        placeSubviews()
    }

    /// The row's shown links in cell coordinates (`TranscriptRowLinks.shown`), kept from the last `placeSubviews` (each
    /// show, state swap and `layout`): the pointer asks on every move.
    private(set) var rowLinks: [ShownLink] = []

    // MARK: Drawing

    /// Times it drew (tests).
    private(set) var draws = 0

    override func draw(_ dirtyRect: NSRect) {
        draws += 1
        guard let row = paintedRow, let context = NSGraphicsContext.current?.cgContext else { return }
        // A streamed chunk's new text fading in (#233): the settled part opaque, each band at its opacity.
        TranscriptRowPainter.paint(row, dirty: dirtyRect, passes: revealPasses(), palette: .appKit(),
                                   symbols: AppKitTranscriptSymbols(), in: context)
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        drawElapsed(at: Self.contentX(width: Double(bounds.width)), in: context)
    }

    /// What the painter draws now (#983): the shown state, the selection, the thumbnails.
    var paintedRow: TranscriptRowPainter.Row? {
        guard let rowLayout else { return nil }
        let thumbnails = self.thumbnails
        return TranscriptRowPainter.Row(
            layout: rowLayout, width: Double(bounds.width), expansion: shownExpansion, highlights: selectionHighlights,
            selectionEmphasized: selectionEmphasized, thumbnail: { thumbnails[$0 ?? ""] }, leavesParts: stretch != nil,
            commands: commands)
    }

    /// The activity row's time in its slot (secondary, monospaced digits), as of now.
    private func drawElapsed(at x: Double, in context: CGContext) {
        guard let slot = elapsedSlot, let text = elapsedText,
              let piece = rowLayout?.pieces.first(where: { $0.layout.decorations.contains(.elapsed(slot)) }) else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: slot.fontSize, weight: .regular)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        let line = CTLineCreateWithAttributedString(string)
        let shift = slot.rightAligned ? CTLineGetTypographicBounds(line, nil, nil, nil) : 0
        context.textPosition = CGPoint(x: x + piece.origin.x + slot.x - shift, y: piece.origin.y + slot.baseline)
        CTLineDraw(line, context)
    }
}

extension TranscriptDrawnCell: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        toolTips.first { $0.tag == tag }?.text ?? ""
    }
}
#endif
