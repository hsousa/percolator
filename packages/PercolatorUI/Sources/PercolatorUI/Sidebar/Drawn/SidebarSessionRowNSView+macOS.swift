#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a drawn Mac session row shows (#1715, ADR 0075): the inputs of `SidebarSessionRowView`, as values.
public struct SidebarSessionRowSpec: Equatable {
    public var content: SidebarRowContent
    /// The title as drawn (an auto-rename typing in); the label keeps `content.name`.
    public var title: String
    /// The provider's name, for the tooltip and the label.
    public var provider: String?
    public var leadingInset: CGFloat
    public var tree: SidebarTreePosition
    /// Allow / Deny show beside the pending tool.
    public var canRespond: Bool
    /// Why the row can't be dragged now: its tooltip when it has no other.
    public var dragHelp: String?

    public init(
        content: SidebarRowContent, title: String, provider: String?, leadingInset: CGFloat, tree: SidebarTreePosition,
        canRespond: Bool, dragHelp: String? = nil
    ) {
        self.content = content
        self.title = title
        self.provider = provider
        self.leadingInset = leadingInset
        self.tree = tree
        self.canRespond = canRespond
        self.dragHelp = dragHelp
    }

    /// The row's id, as `SidebarSessionRowView`'s host gives it.
    public var rowID: String { "session-row-\(content.name)" }

    var approvalTool: String? { SidebarRowText.approvalTool(content.pending) }
    var trailing: [SidebarRowStyle.TrailingItem] { SidebarRowStyle.trailingItems(content) }
    var rollup: SidebarRollupStyle? {
        trailing.contains(.childrenRollup) ? content.childrenRollup.flatMap(SidebarRollupStyle.init) : nil
    }
}

/// A Mac session row drawn by one AppKit view (#1715, ADR 0075): the look and the accessibility elements of
/// `SidebarSessionRowView` with no SwiftUI per row, so a scroll and a session's updates build nothing. Only a pending
/// approval's tool and buttons are hosted (`ApprovalPart`), as the transcript hosts its pending question.
///
/// Elements: the title is the leaf (`session-row-<name>`, the combined label read when asked, never on a timer); the ↗
/// and the children's chevron are buttons beside it; Allow / Deny are the hosted buttons.
public final class SidebarSessionRowNSView: NSView {
    public var spec: SidebarSessionRowSpec? {
        didSet {
            guard spec != oldValue else { return }
            invalidate()
        }
    }

    /// The children's chevron.
    public var onToggleChildren: (() -> Void)?
    /// The ↗ of a child of another project's session.
    public var onOpenParent: ((SessionID) -> Void)?
    /// Allow / Deny; nil shows the tool alone.
    public var respond: ((PermissionDecision) -> Void)? {
        didSet { if spec?.approvalTool != nil { placeApproval() } }
    }

    private enum Control: Equatable { case parentMarker, childrenToggle }

    private var spinner: GlyphSpinnerNSView?
    private var approvalHost: NSHostingView<AnyView>?
    private var hovered: Control? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    private var pressed: Control?
    private var laidOutWidth: CGFloat = -1
    private var cachedLayout: SidebarSessionRowLayout?
    private lazy var leaf = Element(row: self, part: .leaf)
    private lazy var parentElement = Element(row: self, part: .parentMarker)
    private lazy var toggleElement = Element(row: self, part: .childrenToggle)

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var isFlipped: Bool { true }

    // MARK: Sizes

    /// SwiftUI's `.body`, the font the hosted headers and the List's rows draw in: the text style's font, whose spacing
    /// differs from `systemFont(ofSize:)` at the same size.
    private static let titleFont = NSFont.preferredFont(forTextStyle: .body)
    private static let unreadTitleFont: NSFont = {
        let bold = titleFont.fontDescriptor.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.bold]])
        return NSFont(descriptor: bold, size: titleFont.pointSize) ?? .systemFont(ofSize: titleFont.pointSize, weight: .bold)
    }()
    private static let captionSize = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    private static let rollupFont = NSFont.monospacedDigitSystemFont(ofSize: captionSize, weight: .regular)
    private static let rollupDot: CGFloat = 7

    static func titleFont(_ content: SidebarRowContent) -> NSFont {
        SidebarRowStyle(content: content).titleWeight == .bold ? unreadTitleFont : titleFont
    }

    private static func rollupWidth(_ style: SidebarRollupStyle?) -> CGFloat {
        guard let style else { return 0 }
        let count = ceil((style.count as NSString).size(withAttributes: [.font: rollupFont]).width)
        return count + (style.dot == nil ? 0 : Spacing.xs + rollupDot)
    }

    private static func approvalView(_ spec: SidebarSessionRowSpec, respond: ((PermissionDecision) -> Void)?) -> AnyView? {
        guard let tool = spec.approvalTool, let pending = spec.content.pending else { return nil }
        return AnyView(
            ApprovalPart(
                tool: tool, pending: pending,
                inlineWidth: SidebarMetrics.approvalWrapWidth - spec.leadingInset - SidebarMetrics.sessionTrailingPadding,
                respond: respond)
            .environment(\.sidebarGeometry, .mac))
    }

    private static func layout(_ spec: SidebarSessionRowSpec, width: CGFloat) -> SidebarSessionRowLayout {
        let titleWidth = ceil((spec.title as NSString).size(withAttributes: [.font: titleFont(spec.content)]).width)
        var approvalHeight: CGFloat?
        // Sized as it will be laid out: beside the tool or under it, by the room (`ApprovalPartLayout`).
        if let view = approvalView(spec, respond: spec.canRespond ? { _ in } : nil) {
            let room = max(0, width - spec.leadingInset - SidebarMetrics.sessionTrailingPadding)
            approvalHeight = ceil(NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: room, height: 10_000)).height)
        }
        return SidebarSessionRowLayout(
            width: width, leadingInset: spec.leadingInset, titleWidth: titleWidth, trailing: spec.trailing,
            rollupWidth: rollupWidth(spec.rollup), approvalHeight: approvalHeight)
    }

    /// The row's height at `width`: one line, taller only while an approval waits.
    public static func height(of spec: SidebarSessionRowSpec, width: CGFloat) -> CGFloat {
        guard spec.approvalTool != nil else { return SidebarMetrics.sessionRowHeight }
        return layout(spec, width: width).height
    }

    private var rowLayout: SidebarSessionRowLayout? {
        guard let spec else { return nil }
        if let cachedLayout, laidOutWidth == bounds.width { return cachedLayout }
        let made = Self.layout(spec, width: bounds.width)
        cachedLayout = made
        laidOutWidth = bounds.width
        return made
    }

    private func invalidate() {
        cachedLayout = nil
        needsDisplay = true
        needsLayout = true
        placeSpinner()
        placeApproval()
        updateAccessibility()
    }

    public override func layout() {
        super.layout()
        if laidOutWidth != bounds.width { cachedLayout = nil }
        placeSpinner()
        approvalHost?.frame = rowLayout?.approval ?? .zero
        updateToolTips()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        placeSpinner()
    }

    // MARK: Pieces

    private var scheme: ColorScheme {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    private func glyphStyle(_ content: SidebarRowContent) -> StatusGlyphStyle {
        StatusGlyphStyle(
            state: content.displayGlyph, kind: content.kind,
            ringsLanding: LandingGlyph.isRinged(differentiateWithoutColor: NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor))
    }

    /// The spinner is the one glyph that isn't drawn: a Core Animation rotation (`GlyphSpinnerArc`).
    private func placeSpinner() {
        guard let spec, let layout = rowLayout, case .spinner = glyphStyle(spec.content).shape else {
            spinner?.isHidden = true
            return
        }
        let view = spinner ?? {
            let made = GlyphSpinnerNSView()
            addSubview(made)
            spinner = made
            return made
        }()
        view.isHidden = false
        if view.frame != layout.glyph { view.frame = layout.glyph }
        let style = glyphStyle(spec.content)
        var color = NSColor.secondaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor(style.color(in: scheme)).cgColor }
        view.arc.update(color: color, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func placeApproval() {
        guard let spec, let view = Self.approvalView(spec, respond: spec.canRespond ? respond : nil) else {
            approvalHost?.removeFromSuperview()
            approvalHost = nil
            return
        }
        if let approvalHost {
            approvalHost.rootView = view
        } else {
            let made = NSHostingView(rootView: view)
            made.sizingOptions = []
            addSubview(made)
            approvalHost = made
        }
        approvalHost?.frame = rowLayout?.approval ?? .zero
    }

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let spec, let layout = rowLayout else { return }
        drawTree(spec.tree)
        drawGlyph(spec.content, in: layout.glyph)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let font = Self.titleFont(spec.content)
        let title = NSAttributedString(string: spec.title, attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        let textHeight = ceil(font.ascender - font.descender + font.leading)
        title.draw(
            with: CGRect(x: layout.title.minX, y: layout.title.midY - textHeight / 2, width: layout.title.width, height: textHeight),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        if let rect = layout.parentMarker { drawControl(.parentMarker, symbol: "arrow.up.right", weight: .regular, in: rect) }
        if let rect = layout.rollup, let style = spec.rollup { drawRollup(style, in: rect) }
        if let rect = layout.childrenToggle {
            drawControl(.childrenToggle, symbol: spec.content.childrenCollapsed ? "chevron.right" : "chevron.down", weight: .semibold, in: rect)
        }
    }

    /// Butt caps, as `SidebarTreeLine`: a round one reaches into the next row.
    private func drawTree(_ tree: SidebarTreePosition) {
        let path = NSBezierPath()
        path.lineWidth = SidebarMetrics.treeLineWidth
        path.lineCapStyle = .butt
        for segment in SidebarSessionRowLayout.tree(tree, height: bounds.height) {
            switch segment {
            case .line(let from, let to):
                path.move(to: from)
                path.line(to: to)
            case .corner(let from, let to, let control):
                path.move(to: from)
                path.curve(to: to, controlPoint: control)
            }
        }
        NSColor.secondaryLabelColor.withAlphaComponent(SidebarMetrics.treeLineOpacity).setStroke()
        path.stroke()
    }

    private func drawGlyph(_ content: SidebarRowContent, in rect: CGRect) {
        let style = glyphStyle(content)
        let color = NSColor(style.color(in: scheme))
        switch style.shape {
        case .none, .spinner:
            break
        case .ring:
            // The spinner's ring at rest: same size and stroke.
            stroke(circleIn: rect, lineWidth: SidebarMetrics.spinnerLineWidth, color: color)
        case .symbol(let name):
            drawSymbol(name, configuration: .init(pointSize: rect.height, weight: .regular), color: color, fitting: rect)
        case .ringed(let name):
            stroke(circleIn: rect, lineWidth: max(1, rect.width / 12), color: color)
            let inner = rect.insetBy(dx: rect.width * 0.23, dy: rect.height * 0.23)
            drawSymbol(name, configuration: .init(pointSize: inner.height, weight: .semibold), color: color, fitting: inner)
        }
    }

    private func stroke(circleIn rect: CGRect, lineWidth: CGFloat, color: NSColor) {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        ring.lineWidth = lineWidth
        color.setStroke()
        ring.stroke()
    }

    /// A symbol in one colour, as SwiftUI's monochrome rendering (its knock-outs kept): scaled to fit `fitting`, or at
    /// its own size centred in `centredIn`.
    private func drawSymbol(
        _ name: String, configuration: NSImage.SymbolConfiguration, color: NSColor, fitting: CGRect? = nil, centredIn: CGRect? = nil
    ) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration),
              image.size.width > 0, image.size.height > 0 else { return }
        var size = image.size
        let box = fitting ?? centredIn ?? .zero
        if fitting != nil {
            let scale = min(box.width / size.width, box.height / size.height)
            size = CGSize(width: size.width * scale, height: size.height * scale)
        }
        let tinted = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(
            in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The count and the worst state's dot, as `SidebarRollupBadge`.
    private func drawRollup(_ style: SidebarRollupStyle, in rect: CGRect) {
        let count = NSAttributedString(string: style.count, attributes: [.font: Self.rollupFont, .foregroundColor: NSColor.secondaryLabelColor])
        let size = count.size()
        count.draw(at: CGPoint(x: rect.minX, y: rect.midY - size.height / 2))
        if let color = style.color {
            NSColor(color).setFill()
            NSBezierPath(ovalIn: CGRect(
                x: rect.maxX - Self.rollupDot, y: rect.midY - Self.rollupDot / 2, width: Self.rollupDot, height: Self.rollupDot)).fill()
        }
    }

    /// A trailing control: its symbol, on a circle while the pointer is over it (`sidebarHoverCircle`).
    private func drawControl(_ control: Control, symbol: String, weight: NSFont.Weight, in rect: CGRect) {
        let lit = hovered == control
        if lit {
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(ovalIn: Self.hoverCircle(around: rect)).fill()
        }
        drawSymbol(
            symbol, configuration: .init(pointSize: Self.captionSize, weight: weight), color: lit ? .labelColor : .secondaryLabelColor,
            centredIn: rect)
    }

    private static func hoverCircle(around rect: CGRect) -> CGRect {
        CGRect(
            x: rect.midX - SidebarMetrics.hoverCircle / 2, y: rect.midY - SidebarMetrics.hoverCircle / 2,
            width: SidebarMetrics.hoverCircle, height: SidebarMetrics.hoverCircle)
    }

    // MARK: Pointer

    /// The control under `point`: its whole hover circle takes the pointer.
    private func control(at point: CGPoint) -> Control? {
        guard let layout = rowLayout else { return nil }
        if let rect = layout.childrenToggle, Self.hoverCircle(around: rect).contains(point) { return .childrenToggle }
        if let rect = layout.parentMarker, Self.hoverCircle(around: rect).contains(point) { return .parentMarker }
        return nil
    }

    public override func mouseMoved(with event: NSEvent) { hovered = control(at: convert(event.locationInWindow, from: nil)) }
    public override func mouseEntered(with event: NSEvent) { hovered = control(at: convert(event.locationInWindow, from: nil)) }
    public override func mouseExited(with event: NSEvent) { hovered = nil }

    /// A press on a control is the control's; anywhere else it is the table's (selection, a drag).
    public override func mouseDown(with event: NSEvent) {
        guard let control = control(at: convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        pressed = control
    }

    public override func mouseDragged(with event: NSEvent) {
        if pressed == nil { super.mouseDragged(with: event) }
    }

    public override func mouseUp(with event: NSEvent) {
        guard let control = pressed else { return super.mouseUp(with: event) }
        pressed = nil
        if self.control(at: convert(event.locationInWindow, from: nil)) == control { perform(control) }
    }

    @discardableResult
    private func perform(_ control: Control) -> Bool {
        switch control {
        case .childrenToggle:
            guard let onToggleChildren else { return false }
            onToggleChildren()
        case .parentMarker:
            guard let onOpenParent, let parent = spec?.content.crossProjectParent else { return false }
            onOpenParent(parent.id)
        }
        return true
    }

    // MARK: Tooltips

    private func updateToolTips() {
        removeAllToolTips()
        guard let layout = rowLayout else { return }
        for rect in [layout.glyph, layout.title, layout.parentMarker, layout.childrenToggle].compactMap({ $0 }) where !rect.isEmpty {
            addToolTip(rect, owner: self, userData: nil)
        }
    }

    /// Read when the pointer rests, so a working row's elapsed time never ticks the row.
    fileprivate func toolTip(at point: NSPoint) -> String {
        guard let spec, let layout = rowLayout else { return "" }
        if let rect = layout.childrenToggle, rect.contains(point) { return toggleLabel(spec.content) }
        if let rect = layout.parentMarker, rect.contains(point), let parent = spec.content.crossProjectParent {
            return SidebarRowText.parentHelp(parent)
        }
        return SidebarRowText.help(spec.content, provider: spec.provider, now: Date()) ?? spec.dragHelp ?? ""
    }

    private func toggleLabel(_ content: SidebarRowContent) -> String {
        content.childrenCollapsed
            ? String(localized: "Expand children", bundle: #bundle) : String(localized: "Collapse children", bundle: #bundle)
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        guard let spec else { return setAccessibilityChildren([]) }
        var children: [Any] = [leaf]
        leaf.setAccessibilityIdentifier(spec.rowID)
        if spec.trailing.contains(.parentMarker), spec.content.crossProjectParent != nil {
            parentElement.setAccessibilityIdentifier("session-parent-\(spec.content.name)")
            children.append(parentElement)
        }
        if spec.trailing.contains(.childrenToggle) {
            toggleElement.setAccessibilityIdentifier("session-children-toggle-\(spec.content.name)")
            children.append(toggleElement)
        }
        if let approvalHost { children.append(approvalHost) }
        setAccessibilityChildren(children)
    }

    /// The element under a screen point: a control, else the title's leaf, else what a view would answer (the buttons).
    public override nonisolated func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // Accessibility calls in on main; the element only goes back to it.
        nonisolated(unsafe) var hit: Any?
        MainActor.assumeIsolated { hit = elementHitTest(point) }
        return hit
    }

    private func elementHitTest(_ point: NSPoint) -> Any? {
        guard let window, let layout = rowLayout else { return super.accessibilityHitTest(point) }
        let inRow = convert(window.convertPoint(fromScreen: point), from: nil)
        if let approvalHost, approvalHost.frame.contains(inRow) { return approvalHost.accessibilityHitTest(point) }
        switch control(at: inRow) {
        case .childrenToggle?: return toggleElement
        case .parentMarker?: return parentElement
        case nil: break
        }
        return layout.title.contains(inRow) ? leaf : super.accessibilityHitTest(point)
    }

    private func rect(of part: Element.Part) -> CGRect {
        guard let layout = rowLayout else { return .zero }
        return switch part {
        case .leaf: layout.title
        case .parentMarker: layout.parentMarker ?? .zero
        case .childrenToggle: layout.childrenToggle ?? .zero
        }
    }

    private func label(of part: Element.Part) -> String {
        guard let spec else { return "" }
        return switch part {
        case .leaf: SidebarRowText.accessibilityLabel(spec.content, provider: spec.provider, now: Date())
        case .parentMarker: spec.content.crossProjectParent.map(SidebarRowText.parentAction) ?? ""
        case .childrenToggle: toggleLabel(spec.content)
        }
    }

    /// An element of the row at a rect in it. Its frame and label are read from the row each time: the row is flipped,
    /// scrolls and is reused, and its label names the elapsed time.
    final class Element: NSAccessibilityElement {
        enum Part { case leaf, parentMarker, childrenToggle }

        private weak var row: SidebarSessionRowNSView?
        private let part: Part

        init(row: SidebarSessionRowNSView, part: Part) {
            self.row = row
            self.part = part
            super.init()
            setAccessibilityParent(row)
            // An element is disabled by default (XCUITest reads it as Disabled, VoiceOver "dimmed").
            setAccessibilityEnabled(true)
            // The leaf is a group, as SwiftUI's `.ignore` element was.
            setAccessibilityRole(part == .leaf ? .group : .button)
        }

        override func accessibilityFrame() -> NSRect {
            guard let row else { return .zero }
            let part = part
            // Accessibility calls in on main.
            return MainActor.assumeIsolated {
                guard let window = row.window else { return .zero }
                return window.convertToScreen(row.convert(row.rect(of: part), to: nil))
            }
        }

        override func accessibilityLabel() -> String? {
            guard let row else { return nil }
            let part = part
            return MainActor.assumeIsolated { row.label(of: part) }
        }

        override func accessibilityHelp() -> String? {
            guard let row, part == .leaf else { return nil }
            return MainActor.assumeIsolated {
                row.spec.flatMap { SidebarRowText.help($0.content, provider: $0.provider, now: Date()) }
            }
        }

        override func accessibilityPerformPress() -> Bool {
            guard let row else { return false }
            let part = part
            return MainActor.assumeIsolated {
                switch part {
                case .leaf: false
                case .parentMarker: row.perform(.parentMarker)
                case .childrenToggle: row.perform(.childrenToggle)
                }
            }
        }
    }
}

extension SidebarSessionRowNSView: NSViewToolTipOwner {
    public func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        toolTip(at: point)
    }
}
#endif
