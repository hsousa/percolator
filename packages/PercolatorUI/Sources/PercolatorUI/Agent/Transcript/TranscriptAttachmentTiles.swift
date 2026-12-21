#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import Quartz

/// A drawn prompt's attachment tiles (ADR 0014, `PromptAttachmentRow`'s look): native tile views in the slot the layout
/// reserved, scrolling sideways from the first when they don't fit (a horizontal scroller: the wheel router sends
/// vertical gestures to the table).
final class TranscriptAttachmentRowView: NSView {
    private let scroll = NSScrollView()
    private let content = FlippedView()
    private(set) var tiles: [TranscriptAttachmentTileView] = []
    private(set) var slot: AttachmentRowSlot?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = content
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    /// Shows `slot`'s tiles reading from `source` (nil: icons only, nothing opens). Tiles of the same attachments are
    /// kept (their thumbnails with them).
    func show(_ slot: AttachmentRowSlot, source: TranscriptAttachments?) {
        let same = self.slot.map { $0.rowID == slot.rowID && $0.tiles.map(\.attachment) == slot.tiles.map(\.attachment) } ?? false
        self.slot = slot
        if !same {
            giveUpFocus()
            tiles.forEach { $0.removeFromSuperview() }
            tiles = slot.tiles.map { TranscriptAttachmentTileView(attachment: $0.attachment, rowID: slot.rowID) }
            tiles.forEach(content.addSubview)
            scroll.contentView.scroll(to: .zero)
        }
        for (tile, placed) in zip(tiles, slot.tiles) {
            tile.frame = placed.rect
            tile.source = source
        }
        content.frame = CGRect(x: 0, y: 0, width: slot.contentWidth, height: slot.rect.height)
        needsLayout = true
    }

    /// Hides the row, its focus given up first.
    func hide() {
        giveUpFocus()
        isHidden = true
    }

    /// A tile keeps the keyboard's focus after Quick Look. Hiding a focused view makes AppKit search the window for the
    /// next key view, and SwiftUI's hosting view then reads its own graph, mid-update in `updateNSView`: AttributeGraph
    /// cycles forever (the app froze). With the window as first responder there is nothing to search for.
    private func giveUpFocus() {
        guard let window, let focused = window.firstResponder as? NSView, focused.isDescendant(of: self) else { return }
        window.makeFirstResponder(nil)
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// One attachment as a native tile (`AttachmentTile`'s faces): an image's thumbnail or placeholder with its `#n` badge
/// over the corner, or a file chip (document glyph, name over size, badge trailing); faded when the host no longer has
/// it. A button: a click opens Quick Look on the stored file (`TranscriptAttachments.previewFile`).
final class TranscriptAttachmentTileView: NSView, QLPreviewPanelDataSource {
    let attachment: PromptAttachment
    let rowID: String
    /// Where thumbnails and previews come from; a new one loads the thumbnail again.
    var source: TranscriptAttachments? {
        didSet {
            guard source !== oldValue else { return }
            loadThumbnail()
            updateAccessibility()
            needsDisplay = true
        }
    }
    private(set) var thumbnail: CGImage?
    private(set) var isMissing = false
    private var load: Task<Void, Never>?
    private var previewURL: URL?
    private var pressed = false

    static let imageCornerRadius = 8.0

    init(attachment: PromptAttachment, rowID: String) {
        self.attachment = attachment
        self.rowID = rowID
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("prompt-attachment-\(rowID)-\(attachment.number)")
        updateAccessibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit { load?.cancel() }

    override var isFlipped: Bool { true }

    var face: AttachmentTile.Face {
        AttachmentTile.face(kind: attachment.info?.kind ?? .image, isMissing: isMissing, canLoad: source != nil)
    }

    var isInteractive: Bool {
        AttachmentTile.isInteractive(isMissing: isMissing, canPreview: source?.previewFile != nil)
    }

    // MARK: Thumbnail

    private func loadThumbnail() {
        load?.cancel()
        load = nil
        thumbnail = nil
        guard let info = attachment.info, info.kind == .image, info.size <= AttachmentLimits.maxReadBytes,
              let source else { return }
        let pixels = Int(PromptBubbleMetrics.attachmentRowHeight * 3)
        load = Task { [weak self] in
            switch await source.previews.outcome(agent: source.agent, id: info.id) {
            case .data(let data):
                let bytes = data.data
                let image = await HighlightedText.cancellable { DecodedImage(FilePresentation.decodeImage(bytes, maxPixels: pixels)) }
                guard let self, !Task.isCancelled, self.source === source else { return }
                self.thumbnail = image?.image
            case .missing:
                guard let self, !Task.isCancelled, self.source === source else { return }
                self.isMissing = true
                self.updateAccessibility()
            case .tooLarge, .unavailable: return
            }
            self?.needsDisplay = true
        }
    }

    private struct DecodedImage: @unchecked Sendable {
        // CGImage is immutable; handed once from the decoding task to the main actor.
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }

    // MARK: Accessibility, tooltip

    private func updateAccessibility() {
        guard let info = attachment.info else { return }
        setAccessibilityLabel(PromptAttachmentRow.accessibilityLabel(for: info, attachment: attachment))
        setAccessibilityEnabled(isInteractive)
        toolTip = PromptAttachmentRow.help(for: info, missing: isMissing)
    }

    override func accessibilityPerformPress() -> Bool {
        open()
        return isInteractive
    }

    // MARK: Click -> Quick Look

    override func mouseDown(with event: NSEvent) { pressed = isInteractive }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        open()
    }

    /// Resolves the stored file, then shows it in Quick Look with this tile as the panel's controller.
    func open() {
        guard isInteractive, let info = attachment.info, let previewFile = source?.previewFile else { return }
        Task { [weak self] in
            guard let url = await previewFile(info), let self, let window = self.window else { return }
            self.previewURL = url
            window.makeFirstResponder(self)
            Self.presentPreview()
        }
    }

    /// Shows (or refreshes) the shared Quick Look panel; it asks the first responder chain for its controller (this
    /// tile). Tests replace it.
    static var presentPreview: @MainActor () -> Void = {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    override var acceptsFirstResponder: Bool { previewURL != nil }

    // Quick Look asks its controller on main.
    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool {
        MainActor.assumeIsolated { previewURL != nil }
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated { panel?.dataSource = self }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
            previewURL = nil
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel?) -> Int {
        MainActor.assumeIsolated { previewURL == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel?, previewItemAt index: Int) -> (any QLPreviewItem)? {
        MainActor.assumeIsolated { previewURL as NSURL? }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if isMissing { context.setAlpha(0.55) }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        switch face {
        case .thumbnail, .placeholder:
            drawImageFace(in: context)
            drawImageEdge(in: context)
            drawBadge(at: CGPoint(x: 4, y: bounds.maxY - 4), alignBottom: true)
        case .file(let symbol):
            drawFileChip(symbol: symbol)
        }
    }

    private func drawImageFace(in context: CGContext) {
        let path = CGPath(roundedRect: bounds, cornerWidth: Self.imageCornerRadius, cornerHeight: Self.imageCornerRadius,
                          transform: nil)
        context.addPath(path)
        context.setFillColor(NSColor.tertiarySystemFill.cgColor)
        context.fillPath()
        if let thumbnail, thumbnail.width > 0, thumbnail.height > 0 {
            context.saveGState()
            context.addPath(path)
            context.clip()
            // Scaled to fill, centred; CGImage draws bottom-up: flipped back within the tile.
            let scale = max(bounds.width / Double(thumbnail.width), bounds.height / Double(thumbnail.height))
            let size = CGSize(width: Double(thumbnail.width) * scale, height: Double(thumbnail.height) * scale)
            context.translateBy(x: bounds.midX - size.width / 2, y: bounds.midY + size.height / 2)
            context.scaleBy(x: 1, y: -1)
            context.draw(thumbnail, in: CGRect(origin: .zero, size: size))
            context.restoreGState()
            return
        }
        let symbol = switch face {
        case .placeholder(let name): name
        default: attachment.info?.kind == .file ? "doc" : "photo"
        }
        Self.drawSymbol(symbol, size: NSFont.preferredFont(forTextStyle: .title2).pointSize, color: .secondaryLabelColor,
                        centredIn: bounds)
    }

    /// The hairline separator edge over the picture (`AttachmentTile`'s `strokeBorder(.separator, lineWidth: 1)`), so a
    /// light image doesn't melt into the background (#948).
    private func drawImageEdge(in context: CGContext) {
        let width = AttachmentTile.imageEdgeWidth
        let inset = bounds.insetBy(dx: width / 2, dy: width / 2)
        let radius = Self.imageCornerRadius - width / 2
        context.addPath(CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setStrokeColor(NSColor.separatorColor.cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }

    private func drawFileChip(symbol: String) {
        let chip = NSBezierPath(roundedRect: bounds, xRadius: AttachmentTile.chipCornerRadius,
                                yRadius: AttachmentTile.chipCornerRadius)
        NSColor.tertiarySystemFill.setFill()
        chip.fill()
        // The document glyph: 30 x 38, its extension (or the warning) inside.
        let glyph = CGRect(x: 10, y: bounds.midY - 19, width: 30, height: 38)
        let glyphPath = NSBezierPath(roundedRect: glyph, xRadius: 4, yRadius: 4)
        NSColor.textBackgroundColor.setFill()
        glyphPath.fill()
        NSColor.separatorColor.setStroke()
        glyphPath.lineWidth = 0.5
        glyphPath.stroke()
        let name = attachment.info?.name ?? ""
        if symbol == AttachmentTile.warningSymbol {
            Self.drawSymbol(symbol, size: NSFont.preferredFont(forTextStyle: .caption1).pointSize, color: .secondaryLabelColor,
                            centredIn: glyph)
        } else {
            let label = NSAttributedString(string: AttachmentTile.extensionLabel(for: name), attributes: [
                .font: NSFont.systemFont(ofSize: 8, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
            ])
            let size = label.size()
            label.draw(at: CGPoint(x: glyph.midX - size.width / 2, y: glyph.midY - size.height / 2))
        }
        let badgeWidth = drawBadge(at: CGPoint(x: bounds.maxX - 10, y: bounds.midY), alignBottom: false, trailing: true)
        let textX = glyph.maxX + Double(Spacing.s)
        let textWidth = bounds.maxX - 10 - badgeWidth - Double(Spacing.s) - textX
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let nameText = NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        let sizeText = attachment.info.map {
            NSAttributedString(string: ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file), attributes: [
                .font: NSFont.preferredFont(forTextStyle: .caption2), .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: style,
            ])
        }
        let nameHeight = nameText.size().height, sizeHeight = sizeText?.size().height ?? 0
        var y = bounds.midY - (nameHeight + (sizeText == nil ? 0 : 1 + sizeHeight)) / 2
        nameText.draw(with: CGRect(x: textX, y: y, width: max(textWidth, 0), height: nameHeight),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        y += nameHeight + 1
        sizeText?.draw(with: CGRect(x: textX, y: y, width: max(textWidth, 0), height: sizeHeight),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The `#n` capsule (caption2 semibold, monospaced digits, on the window background at 0.85); returns its width.
    @discardableResult
    private func drawBadge(at point: CGPoint, alignBottom: Bool, trailing: Bool = false) -> Double {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize,
                                                    weight: .semibold)
        let text = NSAttributedString(string: PromptAttachmentRow.badge(attachment),
                                      attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let size = text.size()
        let capsule = CGSize(width: size.width + 8, height: size.height + 2)
        let x = trailing ? point.x - capsule.width : point.x
        let y = alignBottom ? point.y - capsule.height : point.y - capsule.height / 2
        let rect = CGRect(x: x, y: y, width: capsule.width, height: capsule.height)
        NSColor.windowBackgroundColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: rect, xRadius: capsule.height / 2, yRadius: capsule.height / 2).fill()
        text.draw(at: CGPoint(x: rect.minX + 4, y: rect.minY + 1))
        return capsule.width
    }

    private static func drawSymbol(_ name: String, size: Double, color: NSColor, centredIn rect: CGRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let imageSize = image.size
        image.draw(in: CGRect(x: rect.midX - imageSize.width / 2, y: rect.midY - imageSize.height / 2,
                              width: imageSize.width, height: imageSize.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
#endif
