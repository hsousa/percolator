import AppKit
import SwiftUI

/// The workspace's shape (#1501): regions are rounded cards floating on the window chrome, whose material is the
/// sidebar's continued into the gutters around them. One rule for every region (main, bottom, side).
enum RegionCard {
    /// The least a card's corner is rounded; a corner by the window's own follows that one (`shape`).
    static let cornerRadius: CGFloat = 10
    /// The chrome showing between the cards and around them; the resize handles live in it.
    static let gutter: CGFloat = 6
    /// Beside the sidebar and under the toolbar: never 0. A card touching a safe-area edge stretched its region's
    /// accessibility frame under it (`TabMoveUITests` dropped under the sidebar); 1 pt is out of it, invisible on the glass.
    static let safeAreaGap: CGFloat = 1
    /// The drag area of a resize handle, centred on its gutter.
    static let handle: CGFloat = 8

    /// Concentric with the window's corners, whatever radius macOS gives them; `cornerRadius` everywhere else. Needs the
    /// window's shape around it: `windowCorners(leading:trailing:)`.
    static var shape: ConcentricRectangle { ConcentricRectangle(corners: .concentric(minimum: .fixed(cornerRadius))) }

    /// Around the notice card above the regions (#1513): the gutters of the cards below it (`regionGutters`), which bring
    /// their own `safeAreaGap` on top.
    static func noticeInsets(atWindowEdge: Bool) -> EdgeInsets {
        EdgeInsets(top: safeAreaGap, leading: atWindowEdge ? gutter : safeAreaGap, bottom: gutter - safeAreaGap, trailing: gutter)
    }

    /// Where the next card starts for a resize handle held at `position` (along the drag's axis): the pointer holds the
    /// gutter's centre, so a drag starts without a jump.
    static func cardEdge(forHandleAt position: CGFloat) -> CGFloat { position + gutter / 2 }
}

extension View {
    /// A region as a card: solid background, clipped to its rounded shape; no edge, the chrome around it sets it off.
    func regionCard() -> some View {
        // A shape fill, never `background(_:in:)`: a style background ignores safe areas, so a card touching the sidebar
        // or the toolbar (no gutter there) stretched its frame under them, AX and drag targets with it (`TabMoveUITests`).
        background { RegionCard.shape.fill(.background) }
            .clipShape(RegionCard.shape)
    }

    /// The gutters around a detail's cards (#1501). Only `RegionCard.safeAreaGap` on top: the toolbar's own margin under its
    /// buttons is the gap, the same as above them. Beside the sidebar only `safeAreaGap` too: the sidebar's own inset is the gap
    /// there (no divider between them); a gutter only where the cards meet the window's edge (sidebar collapsed).
    func regionGutters() -> some View {
        modifier(RegionGutters())
    }

    /// A region's tab bar heading its card: solid, a hairline under it, which the selected tab's underline sits on;
    /// nothing scrolls under it (#1501, #1485).
    func tabBarChrome() -> some View {
        overlay(alignment: .bottom) { Divider() }
    }
}

extension EnvironmentValues {
    /// The radius of the window's bottom corners (`readsWindowCorners`), 0 where they are square (full screen).
    @Entry var windowCornerRadius: CGFloat = 0
}

extension View {
    /// Hands the window's corner radius to the columns inside: a split view doesn't pass its container's shape on, so a
    /// concentric shape in a column finds no corner to follow. On the split view, at the window's edges.
    func readsWindowCorners() -> some View { modifier(WindowCornerReader()) }

    /// Declares which bottom corners of this view are the window's, for the `RegionCard.shape` inside.
    func windowCorners(leading: Bool, trailing: Bool) -> some View {
        modifier(WindowCorners(leading: leading, trailing: trailing))
    }
}

private struct WindowCornerReader: ViewModifier {
    @State private var radius: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.windowCornerRadius, radius)
            .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.bottomTrailing.width } action: { radius = $0 }
    }
}

private struct WindowCorners: ViewModifier {
    let leading: Bool
    let trailing: Bool
    @Environment(\.windowCornerRadius) private var radius

    func body(content: Content) -> some View {
        content.containerShape(UnevenRoundedRectangle(
            bottomLeadingRadius: leading ? radius : 0, bottomTrailingRadius: trailing ? radius : 0
        ))
    }
}

private struct RegionGutters: ViewModifier {
    @State private var atWindowEdge = true

    func body(content: Content) -> some View {
        content
            .padding(EdgeInsets(top: RegionCard.safeAreaGap, leading: atWindowEdge ? RegionCard.gutter : RegionCard.safeAreaGap, bottom: RegionCard.gutter, trailing: RegionCard.gutter))
            .windowCorners(leading: atWindowEdge, trailing: true)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).minX < 1 } action: { atWindowEdge = $0 }
    }
}

/// The window chrome behind the workspace's cards, built like the sidebar so sidebar and gutters read as one surface
/// that takes the desktop's tint (#1501): macOS 27 draws the sidebar column as Liquid Glass over a behind-window material,
/// so this is that material across the window with Liquid Glass over it only right of the sidebar (glass on glass
/// reads as a different surface). Takes no clicks and is no accessibility element. Only ever behind the whole split
/// view (`RootView`), never under workspace content: AppKit sends a drag to the topmost NSView under the pointer, so
/// one behind the layer-drawn tab bars took their drops (`TabMoveUITests`).
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView { ChromeView() }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private final class ChromeView: NSVisualEffectView {
    private let glass = NSGlassEffectView()
    private var observers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .sidebar
        blendingMode = .behindWindow
        state = .followsWindowActiveState
        addSubview(glass)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard window != nil else { return }
        // The split view is a sibling (this sits behind it): follow its sidebar as it resizes and collapses.
        observers = [NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Any window's split view: a relayout only re-reads this window's sidebar edge.
            MainActor.assumeIsolated { self?.needsLayout = true }
        }]
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let split = window?.contentView.flatMap(Self.splitView(in:))
        let edge = split.flatMap(Self.shownSidebar(in:)).map { convert($0.frame, from: $0.superview).maxX } ?? 0
        glass.frame = NSRect(x: edge, y: 0, width: max(0, bounds.width - edge), height: bounds.height)
        // The first column is the sidebar's: collapsed it is hidden but keeps its glass, so a window that starts
        // collapsed matches too.
        if let model = split?.arrangedSubviews.first.flatMap(Self.glass(in:)) { Self.copyVariant(from: model, to: glass) }
    }

    /// The sidebar column: the split view's one arranged column narrower than it (the detail column spans the whole
    /// width, under the sidebar); nil while the sidebar is collapsed.
    private static func shownSidebar(in split: NSSplitView) -> NSView? {
        let columns = split.arrangedSubviews.filter { !$0.isHidden && $0.frame.width > 0 && $0.frame.width < split.bounds.width - 1 }
        return columns.min(by: { $0.frame.minX < $1.frame.minX })
    }

    /// The sidebar's glass is a sidebar variant of Liquid Glass that the public API can't ask for: copied by key from
    /// the sidebar's own glass, so the two match. Keys AppKit no longer has leave the regular glass.
    private static let variantKeys = ["_variant", "_adaptiveAppearance"]

    private static func copyVariant(from model: NSGlassEffectView, to glass: NSGlassEffectView) {
        for key in variantKeys where model.responds(to: NSSelectorFromString(key))
            && glass.responds(to: NSSelectorFromString("set\(key):")) {
            guard let value = model.value(forKey: key) as? NSObject else { continue }
            if (glass.value(forKey: key) as? NSObject) != value { glass.setValue(value, forKey: key) }
        }
    }

    private static func glass(in view: NSView) -> NSGlassEffectView? {
        if let glass = view as? NSGlassEffectView { return glass }
        for child in view.subviews { if let glass = glass(in: child) { return glass } }
        return nil
    }

    private static func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for child in view.subviews { if let split = splitView(in: child) { return split } }
        return nil
    }
}

/// Behind the sidebar's content (#1501): hides the split view's hairline and shadow at the sidebar's edge, so sidebar
/// and gutters are one surface. Draws nothing. Behind the sidebar's `List` (an AppKit table, the topmost view for its
/// drops), never under drop-taking SwiftUI.
struct SidebarChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SplitSeamHider() }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class SplitSeamHider: NSView {
    private var observers: [NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let split = enclosingSplitView else { return }
        // The split view shows its divider again while the sidebar is resized: hide it after every resize too.
        observers = [NSSplitView.willResizeSubviewsNotification, NSSplitView.didResizeSubviewsNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: split, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hideSplitSeams() }
            }
        }
        hideSplitSeams()
    }

    override func layout() {
        super.layout()
        hideSplitSeams()
    }

    private var enclosingSplitView: NSSplitView? {
        var ancestor = superview
        while let view = ancestor, !(view is NSSplitView) { ancestor = view.superview }
        return ancestor as? NSSplitView
    }

    /// Hides the enclosing split view's divider and shadow views: the subviews that are no column, by class name (the
    /// classes are AppKit's own; a rename only brings the seam back). Transparent as well as hidden: the split view
    /// unhides its divider during a resize. The divider keeps resizing: the split view tracks the drag itself.
    private func hideSplitSeams() {
        guard let split = enclosingSplitView else { return }
        for view in split.subviews where !split.arrangedSubviews.contains(view) && Self.isSeam(view) {
            if !view.isHidden { view.isHidden = true }
            if view.alphaValue != 0 { view.alphaValue = 0 }
        }
    }

    static func isSeam(_ view: NSView) -> Bool {
        let name = NSStringFromClass(type(of: view))
        return name.contains("Divider") || name.contains("Shadow")
    }
}
