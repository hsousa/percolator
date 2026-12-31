#if os(macOS)
import AppKit

/// A reply's boxes while a divider is dragged (#1696): fills, borders and rules as layers under its cell, so they reach
/// the column's edge on every frame while the cell's picture, its text, stays as drawn.
final class TranscriptStretchBoxes: NSView {
    private var boxes: [TranscriptResizeSteps.Box] = []
    private var layers: [CALayer] = []
    private var slack = 0.0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `boxes`, in this view's coordinates, each `slack` wider than laid out.
    func show(_ boxes: [TranscriptResizeSteps.Box], slack: Double) {
        guard boxes != self.boxes || slack != self.slack || layers.count != boxes.count else { return }
        let changed = boxes != self.boxes
        self.boxes = boxes
        self.slack = slack
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while layers.count > boxes.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < boxes.count {
            let box = CALayer()
            layer?.addSublayer(box)
            layers.append(box)
        }
        for (layer, box) in zip(layers, boxes) {
            layer.frame = CGRect(x: box.rect.minX, y: box.rect.minY, width: box.rect.width + slack, height: box.rect.height)
        }
        if changed { colour() }
    }

    /// The frames of the boxes shown (tests).
    var frames: [CGRect] { layers.map(\.frame) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colour()
    }

    private func colour() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let palette = TranscriptPalette.appKit(in: effectiveAppearance)
        for (layer, box) in zip(layers, boxes) {
            layer.cornerRadius = box.radius
            switch box.kind {
            case .fill(let style): (layer.backgroundColor, layer.borderWidth) = (palette(.fill(style)), 0)
            case .border(let style): (layer.backgroundColor, layer.borderColor, layer.borderWidth) = (nil, palette(.fill(style)), 1)
            case .rule: (layer.backgroundColor, layer.borderWidth) = (palette(.rule), 0)
            }
        }
    }
}

/// What a drawn cell moves by itself while its text stays (`TranscriptResizeSteps.Parts`).
extension TranscriptDrawnCell {
    /// Reads the row's parts again (another layout or state) and places them.
    func updateStretchParts() {
        stretchParts = stretch == nil ? nil : rowLayout.map {
            TranscriptResizeSteps.parts($0, expansion: shownExpansion, x: Self.contentX(width: Double(bounds.width)))
        }
        placeStretched()
    }

    /// The boxes, the header's toggles, Copy and the clip views at the current stretch.
    func placeStretched() {
        guard let stretch, let parts = stretchParts, let row = superview else {
            stretchBoxes?.removeFromSuperview()
            stretchSymbols.forEach { $0.isHidden = true }
            return
        }
        let boxes = stretchBoxes ?? TranscriptStretchBoxes()
        stretchBoxes = boxes
        if boxes.superview !== row { row.addSubview(boxes, positioned: .below, relativeTo: self) }
        if boxes.frame != frame { boxes.frame = frame }
        boxes.show(parts.boxes, slack: stretch)
        while stretchSymbols.count < parts.symbols.count {
            let view = NSImageView()
            view.imageScaling = .scaleNone
            view.setAccessibilityElement(false)
            addSubview(view)
            stretchSymbols.append(view)
        }
        for (index, view) in stretchSymbols.enumerated() {
            guard index < parts.symbols.count else {
                view.isHidden = true
                continue
            }
            let slot = parts.symbols[index]
            view.isHidden = false
            view.image = AppKitTranscriptSymbols.symbol(slot.name, size: slot.pointSize ?? slot.rect.width / StatusRowLayout.symbolWidthRatio,
                                                        color: AppKitTranscriptColours.color(slot.tint))
            view.frame = slot.rect.offsetBy(dx: stretch, dy: 0)
        }
        for (button, rect) in zip(copyButtons, parts.copies) { button.frame = rect.offsetBy(dx: stretch, dy: 0) }
        for (view, rect) in zip(clipViews, parts.clips) {
            view.frame = CGRect(x: rect.minX, y: rect.minY, width: rect.width + stretch, height: rect.height)
        }
    }
}
#endif
