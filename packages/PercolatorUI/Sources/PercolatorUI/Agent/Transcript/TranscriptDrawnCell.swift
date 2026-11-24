#if os(macOS)
import AppKit
import CoreText

/// A custom-drawn row's cell (ADR 0014): places and draws a finished `RowLayout` (laid out off main), nothing else: no
/// hosting root, no measuring. Content sits in the conversation column (centred, `TranscriptColumn.horizontalPadding`
/// inside it). Colours resolve per `TextRole` at draw time. Besides drawing it
/// fetches its file images' thumbnails and reports clicks on its expansion toggle.
final class TranscriptDrawnCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-drawn-cell")

    /// A file image's thumbnail as the cell has it.
    enum Thumbnail: Equatable {
        case loading
        case image(CGImage)
        /// Unreadable, or no `files`: "Image unavailable" inside the slot.
        case unavailable

        var isImage: Bool { if case .image = self { true } else { false } }
    }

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
    /// Opens the Diff tab on a diff block's file (`TranscriptTable.Input.diffOpener`); nil: no Open in Diff Pane.
    var openDiff: ((String) -> Void)? {
        didSet { placeSubviews() }
    }
    /// Task keys by tool call (`TranscriptTable.Input.taskKeys`).
    var taskKeys: [String: String] = [:] {
        didSet { if taskKeys != oldValue { placeSubviews() } }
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
    /// Spinners: the activity row's, a running tool's (several in a subagent).
    private(set) var spinners: [GlyphSpinnerNSView] = []
    var spinner: GlyphSpinnerNSView? { spinners.first { !$0.isHidden } }
    /// The compacting card's indeterminate bar (#910), the cell's own view like the spinners.
    private(set) var progressBars: [CompactionBarNSView] = []
    var progressBar: CompactionBarNSView? { progressBars.first { !$0.isHidden } }
    private(set) var openTaskButton: NSButton?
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
        if newRow {
            dropThumbnails()
            copyButtons.forEach { $0.resetFlash() }
            selectionDrag = nil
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
        guard let collapsingFrom, let rowLayout, Double(bounds.height) > rowLayout.height(expansion) + 0.5 else { return expansion }
        return collapsingFrom
    }

    /// Where the row's all-open positions draw in the shown state.
    var geometry: FoldGeometry { FoldGeometry(folds: rowLayout?.folds ?? [], expansion: shownExpansion) }

    /// Whether a piece draws in the row's current state (expanded-only and collapsed-only pieces swap once the row is
    /// back at its collapsed height: a collapse wipes the expanded pieces first); a folded-away piece doesn't.
    func isShown(_ piece: RowLayout.PlacedPiece) -> Bool {
        if piece.expandedOnly { return drawsExpandedPieces }
        if piece.collapsedOnly { return !drawsExpandedPieces }
        if let condition = piece.shownWhen {
            let fold = rowLayout?.folds.first { $0.key == condition.key }
            guard (shownExpansion[condition.key] ?? fold?.expandsByDefault ?? false) == condition.expanded else { return false }
        }
        return !geometry.hides(top: piece.origin.y, bottom: piece.origin.y + piece.layout.height)
    }

    /// Retry, the spinners, Open in Tasks and the tiles where the layout put them (hidden when it has none, Retry also
    /// without `retry`, Open in Tasks without `openTask` or a task for the call).
    func placeSubviews() {
        let x = Self.contentX(width: Double(bounds.width))
        var retryRect: CGRect?, spinnerRects: [CGRect] = [], barRects: [CGRect] = [], openRect: (CGRect, String)?
        var tiles: (AttachmentRowSlot, CGRect, Double)?
        var clips: [(ClipSlot, CGRect)] = [], copies: [(CGRect, String)] = [], opens: [(CGRect, String)] = []
        for (decoration, placed) in shownDecorations() {
            let origin = CGPoint(x: x + placed.origin.x, y: placed.origin.y)
            switch decoration {
            case .retry(let rect): retryRect = rect.offsetBy(dx: origin.x, dy: origin.y)
            case .spinner(let rect): spinnerRects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
            case .indeterminateBar(let rect): barRects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
            case .attachments(let slot): tiles = (slot, slot.rect.offsetBy(dx: origin.x, dy: origin.y), placed.opacity)
            case .openInTasks(let rect, let tool):
                if openTask != nil, let key = taskKeys[tool] { openRect = (rect.offsetBy(dx: origin.x, dy: origin.y), key) }
            case .clip(let slot): clips.append((slot, slot.rect.offsetBy(dx: origin.x, dy: origin.y)))
            case .copyCode(let rect, let code): copies.append((rect.offsetBy(dx: origin.x, dy: origin.y), code))
            case .openDiff(let rect, let path):
                if openDiff != nil { opens.append((rect.offsetBy(dx: origin.x, dy: origin.y), path)) }
            default: break
            }
        }
        placeOpenDiffs(opens)
        placeOpenTask(openRect)
        if let retryRect, retry != nil {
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
        if let (slot, rect, opacity) = tiles {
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
            attachmentRow?.isHidden = true
        }
        placeClips(clips)
        placeCopies(copies)
        updateClipHighlights()
        rowLinks = rowLayout?.links(geometry: geometry, isShown: isShown) ?? []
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

    /// The files each shown Open in Diff Pane button opens, by index.
    private(set) var openDiffButtons: [TranscriptCellButton] = []
    private var openDiffPaths: [String] = []

    /// An Open in Diff Pane per diff block under the session's folder (#851), its file the block's.
    private func placeOpenDiffs(_ opens: [(CGRect, String)]) {
        while openDiffButtons.count < opens.count {
            let title = String(localized: "Open in Diff Pane", bundle: .module)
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

    /// Retry's and Open in Tasks' button: drawn and pressed (VoiceOver, keyboard) natively, but its clicks are the
    /// cell's (`Press.retry`, `.openTask`), as Copy's: one press path for every click in a drawn row (#765).
    final class TranscriptCellButton: NSButton {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    // MARK: Elapsed time

    /// The activity row's time slot, if the row has one.
    var elapsedSlot: ElapsedSlot? {
        shownDecorations().lazy.compactMap { if case .elapsed(let slot) = $0.0 { slot } else { nil } }.first
    }

    /// What the time slot shows now (nil: under `TurnActivityRules.elapsedThreshold`, or no slot).
    var elapsedText: String? { elapsedSlot.flatMap { TurnActivityRules.elapsed(since: $0.start, now: now()) } }

    /// Once a second from the turn's start (the seconds change on the second) while the row shows a time slot in a
    /// window; only the slot redraws, nothing lays out.
    private func updateElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        guard let slot = elapsedSlot, window != nil else { return }
        let fraction = now().timeIntervalSince(slot.start).truncatingRemainder(dividingBy: 1)
        let timer = Timer(fire: now().addingTimeInterval(1 - max(fraction, 0)), interval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickElapsed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    /// Redraws the time slot (the timer's tick).
    func tickElapsed() {
        guard let slot = elapsedSlot else { return }
        let x = Self.contentX(width: Double(bounds.width))
        let piece = rowLayout?.pieces.first { $0.layout.decorations.contains(.elapsed(slot)) }
        let top = piece.map { Double($0.origin.y) } ?? 0
        setNeedsDisplay(CGRect(x: x + slot.x, y: top, width: bounds.width - x - slot.x, height: bounds.height - top))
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
        guard let rowLayout, rowLayout.collapsedHeight != nil else { return false }
        return shownExpansion[rowLayout.expansionID] ?? false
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

    /// Where the layout's x = 0 falls in a cell `width` wide.
    static func contentX(width: Double) -> Double {
        let column = min(width, Double(ContentWidth.conversation))
        return (width - column) / 2 + TranscriptColumn.horizontalPadding / 2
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
        let x = Self.contentX(width: Double(bounds.width))
        var result: [(key: String, rect: CGRect)] = []
        for placed in rowLayout.pieces {
            for case .chevron(let rect) in placed.layout.decorations {
                result.append((rowLayout.expansionID, rect.offsetBy(dx: x + placed.origin.x, dy: placed.origin.y)))
            }
        }
        let geometry = self.geometry
        for fold in rowLayout.folds {
            guard let rect = fold.chevron, !geometry.hides(top: rect.minY, bottom: rect.maxY) else { continue }
            result.append((fold.key, geometry.rect(rect).offsetBy(dx: x, dy: 0)))
        }
        return result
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
            view.image = Self.symbol("chevron.right", size: rect.height, color: .secondaryLabelColor, weight: .semibold)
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

    /// The row's shown links in row coordinates, kept from the last `placeSubviews` (each show and state swap): the
    /// pointer asks on every move.
    private(set) var rowLinks: [ShownLink] = []

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let rowLayout, let context = NSGraphicsContext.current?.cgContext else { return }
        let x = Self.contentX(width: Double(bounds.width))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        // A streamed chunk's new text fading in (#233): the settled part opaque, each band at its opacity.
        for pass in revealPasses() {
            context.saveGState()
            if let after = pass.after { context.clip(to: after.after.map { $0.offsetBy(dx: x, dy: 0) }) }
            if let through = pass.through { context.clip(to: through.through.map { $0.offsetBy(dx: x, dy: 0) }) }
            let faded = pass.alpha < 1 || pass.sweep != nil
            if faded {
                context.setAlpha(pass.alpha)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            drawRow(rowLayout, at: x, dirtyRect: dirtyRect, in: context, pass: pass)
            if let sweep = pass.sweep { applySweepMask(sweep, in: context) }
            if faded { context.endTransparencyLayer() }
            context.restoreGState()
        }
        drawElapsed(at: x, in: context)
    }

    /// A large chunk's sweep (#856): the pass's drawing kept opaque above `front - edge`, cleared below `front`, linear
    /// between (a soft vertical mask over the transparency layer).
    private func applySweepMask(_ sweep: StreamingReveal.Sweep.Mask, in context: CGContext) {
        let colours = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colours, locations: [0, 1]) else { return }
        context.saveGState()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: sweep.front - sweep.edge), end: CGPoint(x: 0, y: sweep.front),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    /// The row's backdrops and shown pieces (the whole of `draw` but the elapsed time), in the current clip: only
    /// what can fall in `pass`'s lines (each fading band draws its few lines, not the row).
    private func drawRow(_ rowLayout: RowLayout, at x: Double, dirtyRect: NSRect, in context: CGContext, pass: StreamingReveal.Pass) {
        let geometry = self.geometry
        // The selection's highlight (#740), under each piece's text.
        let highlights = selectionHighlights
        for backdrop in rowLayout.backdrops {
            let rect = geometry.rect(backdrop.rect).offsetBy(dx: x, dy: 0)
            guard rect.height > 0.5, rect.intersects(dirtyRect), pass.touches(top: rect.minY, bottom: rect.maxY) else { continue }
            Self.draw(backdrop, in: rect, context: context)
        }
        for placed in rowLayout.pieces where isShown(placed) {
            let top = placed.origin.y
            // A fold cutting the piece (a clamped output): drawn to the cut, fading out above it.
            let cut = geometry.clipHeight(top: top, bottom: top + placed.layout.height)
            let pieceX = x + placed.origin.x, pieceY = geometry.y(top)
            guard CGRect(x: 0, y: pieceY - placed.quoteBarAbove, width: bounds.width,
                         height: placed.layout.height + placed.quoteBarAbove).intersects(dirtyRect),
                  pass.touches(top: pieceY - placed.quoteBarAbove, bottom: pieceY + placed.layout.height) else { continue }
            context.saveGState()
            if let clip = [placed.clipHeight, cut].compactMap({ $0 }).min() {
                context.clip(to: CGRect(x: 0, y: pieceY, width: bounds.width, height: clip))
            }
            // A dimmed piece (a queued prompt) composites as one group, as SwiftUI's `.opacity` on the block does.
            let grouped = placed.opacity < 1
            if grouped {
                context.setAlpha(placed.opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            for decoration in placed.layout.decorations {
                draw(decoration, at: CGPoint(x: pieceX, y: pieceY), in: context)
            }
            if let bar = placed.layout.quoteBar {
                context.setFillColor(Self.quoteBarColor.cgColor)
                // Up into the space above when the row above carries the same bar: one continuous bar.
                context.fill(CGRect(x: pieceX + bar.minX, y: pieceY + bar.minY - placed.quoteBarAbove,
                                    width: bar.width, height: bar.height + placed.quoteBarAbove))
            }
            let fade = placed.layout.decorations.lazy.compactMap { if case .fade(let rect) = $0 { rect } else { nil } }.first
                ?? cut.map { cut in
                    let height = min(PromptBubbleMetrics.fadeHeight, cut)
                    return CGRect(x: 0, y: cut - height, width: bounds.width, height: height)
                }
            let band = pieceY..<(pieceY + placed.layout.height)
            let pieceHighlights = highlights.filter { band.contains($0.midY) }
            if !pieceHighlights.isEmpty {
                context.setFillColor(selectionColor.cgColor)
                pieceHighlights.forEach { context.fill($0.offsetBy(dx: x, dy: 0)) }
            }
            if fade != nil { context.beginTransparencyLayer(auxiliaryInfo: nil) }
            for text in placed.layout.texts {
                Self.drawText(text.layout, at: CGPoint(x: pieceX + text.origin.x, y: pieceY + text.origin.y),
                              marker: text.role == .marker, dirty: dirtyRect, in: context)
            }
            if let fade {
                Self.fadeOut(fade.offsetBy(dx: pieceX, dy: pieceY), in: context)
                context.endTransparencyLayer()
            }
            if grouped { context.endTransparencyLayer() }
            context.restoreGState()
        }
    }

    /// The activity row's time in its slot (tertiary, monospaced digits), as of now.
    private func drawElapsed(at x: Double, in context: CGContext) {
        guard let slot = elapsedSlot, let text = elapsedText,
              let piece = rowLayout?.pieces.first(where: { $0.layout.decorations.contains(.elapsed(slot)) }) else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: slot.fontSize, weight: .regular)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        let line = CTLineCreateWithAttributedString(string)
        context.textPosition = CGPoint(x: x + piece.origin.x + slot.x, y: piece.origin.y + slot.baseline)
        CTLineDraw(line, context)
    }

    private func draw(_ decoration: PieceLayout.Decoration, at origin: CGPoint, in context: CGContext) {
        switch decoration {
        case .rule(let rect):
            context.setFillColor(Self.ruleColor.cgColor)
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
        case .thoughtBar(let rect):
            context.setFillColor(Self.thoughtBarColor.cgColor)
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
        case .chevron:
            break  // its own view (`chevron`), so its turn animates
        case .image(let slot):
            drawImage(slot, in: slot.rect.offsetBy(dx: origin.x, dy: origin.y))
        case .bubble(let rect):
            let radius = PromptBubbleMetrics.cornerRadius
            context.setFillColor(Self.bubbleColor.cgColor)
            context.addPath(CGPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), cornerWidth: radius,
                                   cornerHeight: radius, transform: nil))
            context.fillPath()
        case .symbol(let slot):
            let size = slot.pointSize ?? slot.rect.width / StatusRowLayout.symbolWidthRatio
            guard let image = Self.symbol(slot.name, size: size, color: Self.color(slot.tint)) else { return }
            let rect = slot.rect.offsetBy(dx: origin.x, dy: origin.y)
            let imageSize = image.size
            image.draw(in: CGRect(x: rect.midX - imageSize.width / 2, y: rect.midY - imageSize.height / 2,
                                  width: imageSize.width, height: imageSize.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .fill(let rect, let radius, let style):
            Self.fill(rect.offsetBy(dx: origin.x, dy: origin.y), radius: radius, color: Self.color(style), in: context)
        case .picture(let slot):
            drawPicture(slot, in: slot.rect.offsetBy(dx: origin.x, dy: origin.y), context: context)
        case .border(let rect, let radius, let style):
            Self.stroke(rect.offsetBy(dx: origin.x, dy: origin.y), radius: radius, color: Self.color(style), in: context)
        case .languageMark(let rect, let mark):
            Self.drawMark(mark, in: rect.offsetBy(dx: origin.x, dy: origin.y))
        // The text pass applies the fade; native views (clip views, Copy) and the time draw the rest.
        case .fade, .attachments, .retry, .spinner, .indeterminateBar, .elapsed, .openInTasks, .clip, .copyCode, .openDiff:
            break
        }
    }

    /// A tool result's picture in its slot (decoded once per slot, `ToolResultPictures`).
    private func drawPicture(_ slot: PictureSlot, in rect: CGRect, context: CGContext) {
        guard let image = ToolResultPictures.image(slot.picture, slot: slot.slot) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // CGImage draws bottom-up: flipped back within its frame.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }

    /// Where a thumbnail draws in its slot `rect`: aspect-fit, leading, centred vertically; nil: an empty image.
    static func fitted(_ image: CGImage, in rect: CGRect) -> CGRect? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(rect.width / Double(image.width), rect.height / Double(image.height))
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        return CGRect(x: rect.minX, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The thumbnail fitted in the slot (leading, centred vertically, rounded), else a placeholder card while it loads,
    /// else "Image unavailable" at the slot's top: always inside the slot (`InlineFileImage`'s states).
    private func drawImage(_ slot: InlineImageSlot, in rect: CGRect) {
        let radius = Self.imageCornerRadius
        switch thumbnails[slot.path ?? ""] {
        case .image(let image):
            guard let frame = Self.fitted(image, in: rect), let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            // CGImage draws bottom-up: flipped back within its frame.
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: frame.size))
        case .unavailable:
            let font = NSFont.preferredFont(forTextStyle: .callout)
            let midY = rect.minY + InlineImageMetrics.unavailableHeight / 2
            var x = rect.minX
            if let symbol = Self.symbol("photo.badge.exclamationmark", size: font.pointSize, color: .secondaryLabelColor) {
                let size = symbol.size
                symbol.draw(in: NSRect(x: x, y: midY - size.height / 2, width: size.width, height: size.height), from: .zero,
                            operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += size.width + Double(Spacing.s)
            }
            let text = NSAttributedString(string: String(localized: "Image unavailable", bundle: .module),
                                          attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
            text.draw(at: CGPoint(x: x, y: midY - text.size().height / 2))
        case .loading, nil:
            let card = CGRect(x: rect.minX, y: rect.minY, width: min(rect.height * 4 / 3, rect.width), height: rect.height)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius).fill()
        }
    }
}
#endif
