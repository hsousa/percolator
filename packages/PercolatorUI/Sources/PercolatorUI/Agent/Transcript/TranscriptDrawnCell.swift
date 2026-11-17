#if os(macOS)
import AppKit
import CoreText

/// A custom-drawn row's cell (ADR 0014): places and draws a finished `RowLayout` (laid out off main), nothing else: no
/// hosting root, no measuring. Content sits in the conversation column as `TranscriptCellContent`'s does (centred,
/// `RowHeightEstimator.horizontalPadding` inside it). Colours resolve per `TextRole` at draw time. Besides drawing it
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
    /// Reduce Motion (the table's): no fade-in, a still spinner.
    var reduceMotion = false
    /// Now, for the activity row's ticking time (tests set it).
    var now: () -> Date = Date.init
    /// The native views a row may carry, made the first time a row needs one: Retry, the activity spinner, the tiles.
    private(set) var retryButton: NSButton?
    /// Spinners: the activity row's, a running tool's (several in a subagent).
    private(set) var spinners: [GlyphSpinnerNSView] = []
    var spinner: GlyphSpinnerNSView? { spinners.first { !$0.isHidden } }
    private(set) var openTaskButton: NSButton?
    private(set) var attachmentRow: TranscriptAttachmentRowView?
    private var elapsedTimer: Timer?
    /// The shown row started a fade-in when it appeared.
    private(set) var fadingIn = false
    /// The shown row fades in once the cell is in a window.
    private var pendingFade = false
    /// The rows the region elements were made for: layout passes update them in place (VoiceOver keeps its focus).
    private var regionsFor: (id: String, version: Int)?
    private var regionElements: [NSAccessibilityElement] = []
    private var thumbnails: [String: Thumbnail] = [:]
    private var thumbnailLoads: [String: Task<Void, Never>] = [:]
    /// What the mouse went down on: released on it, it acts.
    private var pressed: Press?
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
        // Until #741 gives each row its text and link elements: the row's text as one element.
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        thumbnailLoads.values.forEach { $0.cancel() }
        elapsedTimer?.invalidate()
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
        if newRow { dropThumbnails() }
        let turned = newRow ? [] : Set(expansion.keys.filter { expansion[$0] != self.expansion[$0] })
        if !newRow, !turned.isEmpty, layout.height(expansion) < layout.height(self.expansion) - 0.5 {
            collapsingFrom = collapsingFrom ?? self.expansion
        } else if newRow || !turned.isEmpty {
            collapsingFrom = nil
        }
        rowLayout = layout
        self.expansion = expansion
        updateAccessibility()
        placeChevrons(turned: animated ? turned : [])
        placeSubviews()
        updateElapsedTimer()
        loadThumbnails(layout)
        if newRow { fadeInIfEntering(layout) }
        needsDisplay = true
    }

    /// A row that fades in (a queued prompt) shown for the first time: from clear to opaque over `Motion.toggleDuration`.
    private func fadeInIfEntering(_ layout: RowLayout) {
        layer?.removeAnimation(forKey: "opacity")
        alphaValue = 1
        fadingIn = false
        pendingFade = layout.fadesIn
        startPendingFade()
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
    private func shownDecorations() -> [(PieceLayout.Decoration, RowLayout.PlacedPiece)] {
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
        var retryRect: CGRect?, spinnerRects: [CGRect] = [], openRect: (CGRect, String)?
        var tiles: (AttachmentRowSlot, CGRect, Double)?
        for (decoration, placed) in shownDecorations() {
            let origin = CGPoint(x: x + placed.origin.x, y: placed.origin.y)
            switch decoration {
            case .retry(let rect): retryRect = rect.offsetBy(dx: origin.x, dy: origin.y)
            case .spinner(let rect): spinnerRects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
            case .attachments(let slot): tiles = (slot, slot.rect.offsetBy(dx: origin.x, dy: origin.y), placed.opacity)
            case .openInTasks(let rect, let tool):
                if openTask != nil, let key = taskKeys[tool] { openRect = (rect.offsetBy(dx: origin.x, dy: origin.y), key) }
            default: break
            }
        }
        placeOpenTask(openRect)
        if let retryRect, retry != nil {
            let button = retryButton ?? {
                let button = NSButton(title: String(localized: "Retry", bundle: .module), target: self,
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
        updateAccessibilityChildren()
    }

    @objc private func retryPressed() { retry?() }

    /// The task key Open in Tasks opens.
    private var openTaskKey: String?

    private func placeOpenTask(_ placement: (CGRect, String)?) {
        guard let (rect, key) = placement else {
            openTaskButton?.isHidden = true
            openTaskKey = nil
            return
        }
        let button = openTaskButton ?? {
            let button = NSButton(title: String(localized: "Open in Tasks", bundle: .module), target: self,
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
        return (width - column) / 2 + RowHeightEstimator.horizontalPadding / 2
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

    // MARK: Accessibility (one element until #741)

    /// A row with a toggle (a thought) is a disclosure button: its text as the label (the thought only while expanded),
    /// Expanded/Collapsed, a press toggles. Any other row: its text as one static text.
    /// A row with regions (#735 kinds) is a container: one element per region (`updateAccessibilityChildren`), its
    /// native views beside them.
    private func updateAccessibility() {
        guard let rowLayout else { return }
        if !rowLayout.regions.isEmpty {
            // A group: its regions and native views are its children (an ignored container hides views listed in it).
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(nil)
            setAccessibilityValue(nil)
            return
        }
        setAccessibilityElement(true)
        // A reused cell drops the last row's regions.
        regionElements = []
        regionsFor = nil
        setAccessibilityChildren(nil)
        let text = Self.text(of: rowLayout, expanded: isExpanded)
        if rowLayout.toggle != nil {
            setAccessibilityRole(.button)
            setAccessibilityLabel(text)
            setAccessibilityValue(isExpanded ? String(localized: "Expanded", bundle: .module)
                                             : String(localized: "Collapsed", bundle: .module))
        } else {
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(nil)
            setAccessibilityValue(text)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id = rowLayout?.expansionID, rowLayout?.toggle != nil else { return false }
        onToggle?(id, false)
        return true
    }

    /// Whether `key` shows expanded (its fold's default when unset).
    func isExpanded(_ key: String) -> Bool {
        expansion[key] ?? rowLayout?.folds.first { $0.key == key }?.expandsByDefault ?? false
    }

    /// A toggle region's key and default.
    func toggleTarget(_ region: AccessibleRegion) -> (String, Bool)? {
        guard let rowLayout else { return nil }
        let key = region.key ?? rowLayout.expansionID
        return (key, rowLayout.folds.first { $0.key == key }?.expandsByDefault ?? false)
    }

    /// The region elements for the current state, at their frames in the cell, then the shown native views.
    private func updateAccessibilityChildren() {
        guard let rowLayout, !rowLayout.regions.isEmpty else { return }
        let x = Self.contentX(width: Double(bounds.width))
        let geometry = self.geometry
        // Folded-away regions aren't elements; the rest as drawn now.
        let shown = rowLayout.regions.filter { !geometry.hides(top: $0.rect.minY, bottom: $0.rect.maxY) }
        if regionsFor?.id != rowLayout.id || regionsFor?.version != rowLayout.version || regionElements.count != shown.count
            || zip(regionElements, shown).contains(where: { ($0 as? RegionElement)?.region != $1 }) {
            regionElements = shown.map { RegionElement(cell: self, region: $0) }
            regionsFor = (rowLayout.id, rowLayout.version)
        }
        for case let (element as RegionElement, region) in zip(regionElements, shown) {
            element.region = region
            element.setAccessibilityParent(self)
            element.setAccessibilityIdentifier(region.id)
            let expanded = region.kind == .toggle ? isExpanded(region.key ?? rowLayout.expansionID) : isExpanded
            element.rectInCell = geometry.rect(region.rect(expanded: expanded)).offsetBy(dx: x, dy: 0)
            let text = region.text(expanded: expanded)
            switch region.kind {
            case .text:
                element.setAccessibilityRole(.staticText)
                element.setAccessibilityValue(text)
            case .picture:
                element.setAccessibilityRole(.button)
                element.setAccessibilityLabel(text)
            case .toggle:
                element.setAccessibilityRole(.button)
                element.setAccessibilityLabel(text)
                element.setAccessibilityValue(expanded ? String(localized: "Expanded", bundle: .module)
                                                       : String(localized: "Collapsed", bundle: .module))
            case .container:
                element.setAccessibilityRole(.group)
                let child = element.textChild ?? RegionElement(cell: self, region: region)
                element.textChild = child
                child.region = region
                child.rectInCell = element.rectInCell
                child.setAccessibilityParent(element)
                child.setAccessibilityRole(.staticText)
                child.setAccessibilityValue(text)
                element.setAccessibilityChildren([child])
            }
        }
        var views: [NSView] = []
        if let retryButton, !retryButton.isHidden { views.append(retryButton) }
        if let openTaskButton, !openTaskButton.isHidden { views.append(openTaskButton) }
        if let attachmentRow, !attachmentRow.isHidden { views += attachmentRow.tiles }
        views.forEach { $0.setAccessibilityParent(self) }
        setAccessibilityChildren(regionElements + views)
    }

    /// The region under a screen point, else the default (a native view, the cell).
    override nonisolated func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // Accessibility calls in on main; the element only goes back to it.
        nonisolated(unsafe) var hit: Any?
        MainActor.assumeIsolated { hit = regionHitTest(point) }
        return hit
    }

    private func regionHitTest(_ point: NSPoint) -> Any? {
        guard let window, rowLayout?.regions.isEmpty == false else { return super.accessibilityHitTest(point) }
        let inCell = convert(window.convertPoint(fromScreen: point), from: nil)
        for view in [retryButton as NSView?, openTaskButton] + (attachmentRow?.tiles ?? []).map({ $0 as NSView? }) {
            guard let view, !view.isHidden, view.convert(view.bounds, to: self).contains(inCell) else { continue }
            return view
        }
        // A toggle over the bubble it sits in wins: later regions are on top.
        let hit = regionElements.reversed().first { ($0 as? RegionElement)?.rectInCell.contains(inCell) == true }
        return hit ?? super.accessibilityHitTest(point)
    }

    /// The regions' elements (for tests).
    var accessibilityRegions: [NSAccessibilityElement] { regionElements }

    /// A region as an element; a toggle's press toggles the row. Its screen frame is computed from the cell each time
    /// (the cell is flipped, scrolls and moves; a stored parent-space frame would be mirrored or stale).
    final class RegionElement: NSAccessibilityElement {
        weak var cell: TranscriptDrawnCell?
        var region: AccessibleRegion
        /// Where it is in the cell's (flipped) coordinates.
        var rectInCell: CGRect = .zero
        /// A container's text element.
        var textChild: RegionElement?

        override func accessibilityFrame() -> NSRect {
            guard let cell else { return .zero }
            let rect = rectInCell
            // Accessibility calls in on main.
            return MainActor.assumeIsolated {
                guard let window = cell.window else { return .zero }
                return window.convertToScreen(cell.convert(rect, to: nil))
            }
        }

        init(cell: TranscriptDrawnCell, region: AccessibleRegion) {
            self.cell = cell
            self.region = region
            super.init()
        }

        override func accessibilityPerformPress() -> Bool {
            // Accessibility calls in on main.
            guard let cell else { return false }
            let region = region
            return MainActor.assumeIsolated {
                switch region.kind {
                case .toggle:
                    guard let (key, defaultValue) = cell.toggleTarget(region) else { return false }
                    cell.onToggle?(key, defaultValue)
                    return true
                case .picture(let slot):
                    return cell.openPicture(slot)
                case .text, .container:
                    return false
                }
            }
        }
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
            view.image = Self.symbol("chevron.right", size: rect.height, color: .tertiaryLabelColor)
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

    // MARK: Toggle

    /// What a press lands on.
    enum Press: Equatable {
        case toggle(key: String, default: Bool)
        case picture(PictureSlot)
    }

    /// A click at `point` (cell coordinates): on a toggle it toggles it, on a picture it opens it (true), else nothing.
    @discardableResult
    func click(at point: CGPoint) -> Bool {
        guard let target = press(at: point) else { return false }
        return perform(target)
    }

    private func perform(_ press: Press) -> Bool {
        switch press {
        case .toggle(let key, let defaultValue):
            onToggle?(key, defaultValue)
            return true
        case .picture(let slot):
            return openPicture(slot)
        }
    }

    /// The toggle or picture under `point` (cell coordinates): the innermost (last laid out) wins.
    func press(at point: CGPoint) -> Press? {
        guard let rowLayout else { return nil }
        let x = Self.contentX(width: Double(bounds.width))
        let point = CGPoint(x: point.x - x, y: point.y)
        if files != nil {
            for case (.picture(let slot), let placed) in shownDecorations()
            where slot.rect.offsetBy(dx: placed.origin.x, dy: placed.origin.y).contains(point) {
                return .picture(slot)
            }
        }
        let geometry = self.geometry
        for fold in rowLayout.folds.reversed() where !geometry.hides(top: fold.toggle.minY, bottom: fold.toggle.maxY) {
            if geometry.rect(fold.toggle).contains(point) { return .toggle(key: fold.key, default: fold.expandsByDefault) }
        }
        if let toggle = rowLayout.toggle(expanded: isExpanded), toggle.contains(point) {
            return .toggle(key: rowLayout.expansionID, default: false)
        }
        return nil
    }

    /// Opens a picture in the viewer (`TranscriptFiles`); false without files.
    @discardableResult
    func openPicture(_ slot: PictureSlot) -> Bool {
        guard let files else { return false }
        files.view(.picture(slot.picture.data, path: slot.path))
        return true
    }

    /// A toggle or picture acts like a button: pressed on it, released on it.
    override func mouseDown(with event: NSEvent) {
        pressed = press(at: convert(event.locationInWindow, from: nil))
        if pressed == nil { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressed else { return super.mouseUp(with: event) }
        self.pressed = nil
        if press(at: convert(event.locationInWindow, from: nil)) == pressed { _ = perform(pressed) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let rowLayout, let context = NSGraphicsContext.current?.cgContext else { return }
        let x = Self.contentX(width: Double(bounds.width))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let geometry = self.geometry
        for backdrop in rowLayout.backdrops {
            let rect = geometry.rect(backdrop.rect).offsetBy(dx: x, dy: 0)
            guard rect.height > 0.5, rect.intersects(dirtyRect) else { continue }
            Self.draw(backdrop, in: rect, context: context)
        }
        for placed in rowLayout.pieces where isShown(placed) {
            let top = placed.origin.y
            // A fold cutting the piece (a clamped output): drawn to the cut, fading out above it.
            let cut = geometry.clipHeight(top: top, bottom: top + placed.layout.height)
            let pieceX = x + placed.origin.x, pieceY = geometry.y(top)
            guard CGRect(x: 0, y: pieceY - placed.quoteBarAbove, width: bounds.width,
                         height: placed.layout.height + placed.quoteBarAbove).intersects(dirtyRect) else { continue }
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
            if fade != nil { context.beginTransparencyLayer(auxiliaryInfo: nil) }
            for text in placed.layout.texts {
                Self.drawText(text.layout, at: CGPoint(x: pieceX + text.origin.x, y: pieceY + text.origin.y),
                              marker: text.role == .marker, in: context)
            }
            if let fade {
                Self.fadeOut(fade.offsetBy(dx: pieceX, dy: pieceY), in: context)
                context.endTransparencyLayer()
            }
            if grouped { context.endTransparencyLayer() }
            context.restoreGState()
        }
        drawElapsed(at: x, in: context)
    }

    /// Erases what was drawn in `rect` progressively, clear at its bottom (a clamped prompt's fade).
    private static func fadeOut(_ rect: CGRect, in context: CGContext) {
        guard let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0, 0, 0, 1],
                                        locations: [0, 1], count: 2) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.setBlendMode(.destinationOut)
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY),
                                   end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        context.restoreGState()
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

    private static func drawText(_ layout: TextLayout, at origin: CGPoint, marker: Bool, in context: CGContext) {
        if !layout.tokens.isEmpty {
            context.setFillColor(tokenColor.cgColor)
            layout.tokens.forEach { context.fill($0.offsetBy(dx: origin.x, dy: origin.y)) }
        }
        if !layout.chips.isEmpty {
            context.setFillColor(chipColor.cgColor)
            for chip in layout.chips {
                let rect = chip.offsetBy(dx: origin.x, dy: origin.y)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
            }
            context.fillPath()
        }
        for line in layout.lines {
            context.textPosition = CGPoint(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
            for case let run as CTRun in CTLineGetGlyphRuns(line.line) as NSArray {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let role = (attributes[NSAttributedString.Key.transcriptRole] as? Int).flatMap(TextRole.init) ?? .primary
                context.setFillColor(color(marker ? .secondary : role).cgColor)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
        for strike in layout.strikes {
            context.setFillColor(color(marker ? .secondary : strike.role).cgColor)
            context.fill(strike.rect.offsetBy(dx: origin.x, dy: origin.y))
        }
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
        // The text pass applies the fade; native views and the time draw the rest.
        case .fade, .attachments, .retry, .spinner, .elapsed, .openInTasks:
            break
        }
    }

    private static func fill(_ rect: CGRect, radius: Double, color: NSColor, in context: CGContext) {
        context.setFillColor(color.cgColor)
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        } else {
            context.fill(rect)
        }
    }

    private static func draw(_ backdrop: RowLayout.Backdrop, in rect: CGRect, context: CGContext) {
        switch backdrop.kind {
        case .fill(let style):
            fill(rect, radius: backdrop.radius, color: color(style), in: context)
        case .border(let style):
            let radius = max(backdrop.radius - 0.5, 0)
            context.setStrokeColor(color(style).cgColor)
            context.setLineWidth(1)
            context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius,
                                   transform: nil))
            context.strokePath()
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

    /// The thumbnail fitted in the slot (leading, centred vertically, rounded), else a placeholder card while it loads,
    /// else "Image unavailable" at the slot's top: always inside the slot (`InlineFileImage`'s states).
    private func drawImage(_ slot: InlineImageSlot, in rect: CGRect) {
        let radius = Self.imageCornerRadius
        switch thumbnails[slot.path ?? ""] {
        case .image(let image):
            guard image.width > 0, image.height > 0 else { return }
            let scale = min(rect.width / Double(image.width), rect.height / Double(image.height))
            let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            let frame = CGRect(x: rect.minX, y: rect.midY - size.height / 2, width: size.width, height: size.height)
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            // CGImage draws bottom-up: flipped back within its frame.
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: size))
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

    /// Configured symbols, made once per name, size and colour (palette colours resolve when drawn, per appearance).
    private static var symbols: [String: NSImage] = [:]

    private static func symbol(_ name: String, size: Double, color: NSColor) -> NSImage? {
        // The colour too: one symbol shows in several tints (a failed footer's red, a warning notice's orange).
        let key = "\(name)|\(size)|\(color)"
        if let hit = symbols[key] { return hit }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        symbols[key] = image
        return image
    }

    /// The row's text as one string (until #741): a list marker before its item's text, an image as its name, a thought
    /// only while expanded.
    static func text(of layout: RowLayout, expanded: Bool = false) -> String {
        RowLayout.text(of: layout.pieces.filter { expanded || !$0.expandedOnly })
    }
}
#endif
