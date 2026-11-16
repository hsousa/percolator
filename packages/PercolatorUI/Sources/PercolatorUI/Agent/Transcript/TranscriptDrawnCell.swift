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
    /// Whether the row's expanded-only pieces draw (the table's `TranscriptRowState`).
    private(set) var isExpanded = false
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
    /// A click on the layout's toggle, with the row's id.
    var onToggle: ((String) -> Void)?
    private var thumbnails: [String: Thumbnail] = [:]
    private var thumbnailLoads: [String: Task<Void, Never>] = [:]
    private var pressedToggle = false
    /// The disclosure chevron: its own view, so its turn animates (`frameCenterRotation`).
    private let chevron = NSImageView()
    /// Whether the chevron's last turn animated.
    private(set) var chevronAnimated = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseIdentifier
        clipsToBounds = true
        // Until #741 gives each row its text and link elements: the row's text as one element.
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        chevron.isHidden = true
        chevron.imageScaling = .scaleNone
        chevron.setAccessibilityElement(false)
        addSubview(chevron)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit { thumbnailLoads.values.forEach { $0.cancel() } }

    override var isFlipped: Bool { true }

    /// Shows `layout`, `expanded` or not (`animated`: the chevron turns over `Motion.toggleDuration`). Reuse is a swap of
    /// layouts; another row's drops the thumbnails (and the loads) of the last one.
    func show(_ layout: RowLayout, expanded: Bool = false, animated: Bool = false) {
        let expanded = layout.collapsedHeight != nil && expanded
        guard layout.id != rowLayout?.id || layout.version != rowLayout?.version || layout.context != rowLayout?.context
            || expanded != isExpanded else { return }
        if layout.id != rowLayout?.id { dropThumbnails() }
        let turns = layout.id == rowLayout?.id && expanded != isExpanded
        rowLayout = layout
        isExpanded = expanded
        updateAccessibility()
        placeChevron(animated: turns && animated)
        loadThumbnails(layout)
        needsDisplay = true
    }

    /// The expanded-only pieces draw: expanded, or collapsing while the row is still taller than collapsed (the row
    /// shrinks over them, clipped: a wipe, never a blank that shrinks).
    var drawsExpandedPieces: Bool {
        guard let collapsed = rowLayout?.collapsedHeight else { return false }
        return isExpanded || Double(bounds.height) > collapsed + 0.5
    }

    override func setFrameSize(_ newSize: NSSize) {
        let collapsing = !isExpanded && rowLayout?.collapsedHeight != nil && newSize.height < frame.height
        super.setFrameSize(newSize)
        if collapsing { needsDisplay = true }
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
    private func updateAccessibility() {
        guard let rowLayout else { return }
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
        guard let id = rowLayout?.id, rowLayout?.toggle != nil else { return false }
        onToggle?(id)
        return true
    }

    // MARK: Chevron

    /// The chevron's turn in degrees (90 = pointing down); nil: the row has none.
    var chevronAngle: Double? { chevron.isHidden ? nil : Double(isExpanded ? 90 : 0) }

    /// Where the chevron sits unturned, in the cell; nil: the row has none.
    private var chevronRect: CGRect? {
        let x = Self.contentX(width: Double(bounds.width))
        return rowLayout?.pieces.lazy.compactMap { placed -> CGRect? in
            for case .chevron(let rect) in placed.layout.decorations {
                return rect.offsetBy(dx: x + placed.origin.x, dy: placed.origin.y)
            }
            return nil
        }.first
    }

    private var placedChevron: CGRect?

    private func placeChevron(animated: Bool) {
        guard let rect = chevronRect else {
            chevron.isHidden = true
            placedChevron = nil
            return
        }
        chevron.isHidden = false
        chevron.image = Self.symbol("chevron.right", size: rect.height, color: .tertiaryLabelColor)
        chevron.frameCenterRotation = 0
        chevron.frame = rect
        placedChevron = rect
        // Clockwise on screen in this flipped view, as SwiftUI's `rotationEffect(.degrees(90))`.
        let angle: CGFloat = isExpanded ? 90 : 0
        chevronAnimated = animated
        if animated {
            chevron.frameCenterRotation = isExpanded ? 0 : 90
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.toggleDuration(reduceMotion: false)
                chevron.animator().frameCenterRotation = angle
            }
        } else {
            chevron.frameCenterRotation = angle
        }
    }

    override func layout() {
        super.layout()
        // Only a moved chevron (a new width) is placed again: a height change mid-animation leaves its turn alone.
        if chevronRect != placedChevron { placeChevron(animated: false) }
    }

    // MARK: Toggle

    /// A click at `point` (cell coordinates): on the layout's toggle it toggles the row (true), else nothing.
    @discardableResult
    func click(at point: CGPoint) -> Bool {
        guard hitsToggle(point), let id = rowLayout?.id else { return false }
        onToggle?(id)
        return true
    }

    private func hitsToggle(_ point: CGPoint) -> Bool {
        guard let toggle = rowLayout?.toggle else { return false }
        return toggle.offsetBy(dx: Self.contentX(width: Double(bounds.width)), dy: 0).contains(point)
    }

    /// The toggle acts like a button: pressed on it, released on it.
    override func mouseDown(with event: NSEvent) {
        pressedToggle = hitsToggle(convert(event.locationInWindow, from: nil))
        if !pressedToggle { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard pressedToggle else { return super.mouseUp(with: event) }
        pressedToggle = false
        click(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let rowLayout, let context = NSGraphicsContext.current?.cgContext else { return }
        let x = Self.contentX(width: Double(bounds.width))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for placed in rowLayout.pieces where drawsExpandedPieces || !placed.expandedOnly {
            let pieceX = x + placed.origin.x, pieceY = placed.origin.y
            guard CGRect(x: 0, y: pieceY - placed.quoteBarAbove, width: bounds.width,
                         height: placed.layout.height + placed.quoteBarAbove).intersects(dirtyRect) else { continue }
            for decoration in placed.layout.decorations {
                draw(decoration, at: CGPoint(x: pieceX, y: pieceY), in: context)
            }
            if let bar = placed.layout.quoteBar {
                context.setFillColor(Self.quoteBarColor.cgColor)
                // Up into the space above when the row above carries the same bar: one continuous bar.
                context.fill(CGRect(x: pieceX + bar.minX, y: pieceY + bar.minY - placed.quoteBarAbove,
                                    width: bar.width, height: bar.height + placed.quoteBarAbove))
            }
            for text in placed.layout.texts {
                Self.drawText(text.layout, at: CGPoint(x: pieceX + text.origin.x, y: pieceY + text.origin.y),
                              marker: text.role == .marker, in: context)
            }
        }
    }

    private static func drawText(_ layout: TextLayout, at origin: CGPoint, marker: Bool, in context: CGContext) {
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
        }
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

    /// Configured symbols, made once per name and size (their palette colours resolve when drawn, per appearance).
    private static var symbols: [String: NSImage] = [:]

    private static func symbol(_ name: String, size: Double, color: NSColor) -> NSImage? {
        let key = "\(name)|\(size)"
        if let hit = symbols[key] { return hit }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        symbols[key] = image
        return image
    }

    // MARK: Colours (as the SwiftUI cells draw them)

    /// `InlineFileImage`'s rounding.
    static let imageCornerRadius = 8.0
    /// Inline code chips: `ProseRenderer`'s primary at `ChipRects.opacity`.
    static var chipColor: NSColor { NSColor.labelColor.withAlphaComponent(ChipRects.opacity) }
    /// `ProseRowView`'s quote bar: secondary at half.
    static var quoteBarColor: NSColor { NSColor.secondaryLabelColor.withAlphaComponent(0.5) }
    /// `Divider`.
    static var ruleColor: NSColor { .separatorColor }
    /// `ThinkingLine`'s bar (`.quaternary`).
    static var thoughtBarColor: NSColor { .quaternaryLabelColor }

    static func color(_ role: TextRole) -> NSColor {
        switch role {
        case .primary, .code: .labelColor
        case .secondary: .secondaryLabelColor
        // SwiftUI `Text` links draw in the tint: the accent colour.
        case .link: .controlAccentColor
        }
    }

    /// The row's text as one string (until #741): a list marker before its item's text, an image as its name, a thought
    /// only while expanded.
    static func text(of layout: RowLayout, expanded: Bool = false) -> String {
        layout.pieces.filter { expanded || !$0.expandedOnly }.map { piece in
            let texts = piece.layout.texts.sorted { $0.role == .marker && $1.role != .marker }.map(\.layout.string.string)
            let images = piece.layout.decorations.compactMap { if case .image(let slot) = $0 { slot.name } else { nil } }
            return (texts + images).joined(separator: " ")
        }.joined(separator: "\n")
    }
}
#endif
