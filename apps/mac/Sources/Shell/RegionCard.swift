import AppKit
import SwiftUI

/// The workspace's shape (#1501): regions are rounded cards floating on the window chrome, the one surface behind the
/// sidebar and the gutters around them. One rule for every region (main, bottom, side).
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
    /// The divider `tabBarChrome()` draws over a tab bar's last point: the bar's content centres above it.
    static let hairline: CGFloat = 1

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
        modifier(CardCorners())
            .background { RegionCard.shape.fill(.background) }
            .clipShape(RegionCard.shape)
    }

    /// The gutters around a detail's cards (#1501). Only `RegionCard.safeAreaGap` on top: the toolbar's own margin under its
    /// buttons is the gap, the same as above them. Beside the sidebar only `safeAreaGap` too: the sidebar's own inset is the gap
    /// there (no divider between them); a gutter only where the cards meet the window's edge (sidebar collapsed).
    func regionGutters() -> some View {
        modifier(RegionGutters())
    }

    /// A region's tab bar heading its card: solid, a hairline under it;
    /// nothing scrolls under it (#1501, #1485).
    func tabBarChrome() -> some View {
        overlay(alignment: .bottom) { Divider() }
    }
}

/// Makes the card's drawn corners the container shape of what it holds, so a view at a card's corner can follow it
/// (`concentricCornerRadii`, 0 away from the corners).
private struct CardCorners: ViewModifier {
    @State private var radii = RectangleCornerRadii()

    func body(content: Content) -> some View {
        content
            .containerShape(UnevenRoundedRectangle(cornerRadii: radii))
            // Outside `containerShape`: resolved against the window's shape, as `RegionCard.shape` is.
            .onGeometryChange(for: RectangleCornerRadii.self) { proxy in
                let window = proxy.concentricCornerRadii ?? RectangleCornerRadii()
                let least = RegionCard.cornerRadius
                return RectangleCornerRadii(
                    topLeading: max(least, window.topLeading), bottomLeading: max(least, window.bottomLeading),
                    bottomTrailing: max(least, window.bottomTrailing), topTrailing: max(least, window.topTrailing))
            } action: { radii = $0 }
    }
}

extension EnvironmentValues {
    /// The radius of the window's bottom corners (`readsWindowCorners`), 0 where they are square (full screen).
    @Entry var windowCornerRadius: CGFloat = 0
}

extension View {
    /// Hands the window's corner radius to the columns inside, which declare the corners that are the window's
    /// (`windowCorners`). On the shell, at the window's edges.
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

/// The window's one surface (#1560, ADR 0057): a behind-window material with Liquid Glass over it, across the whole window,
/// so the sidebar, the toolbar and the gutters between the cards take the desktop's tint as one, with no edge for a strong
/// colour to break at. Public API only. Takes no clicks and is no accessibility element. Only ever behind the whole shell
/// (`RootView`), never under workspace content: AppKit sends a drag to the topmost NSView under the pointer, so one behind
/// the layer-drawn tab bars took their drops (`TabMoveUITests`).
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView { ChromeView() }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private final class ChromeView: NSVisualEffectView {
    private let glass = NSGlassEffectView()
    private var observers: [NSObjectProtocol] = []

    /// Regular glass is brighter than the system sidebar's, a variant with no public API: this much black brings it to the
    /// same level, measured over white, black, gray and strong colours in both appearances (#1560).
    private static let tint = NSColor(name: nil) { appearance in
        .black.withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.34 : 0.07)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .sidebar
        blendingMode = .behindWindow
        state = .followsWindowActiveState
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        glass.cornerRadius = 0
        glass.tintColor = Self.tint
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
        guard let window else { return }
        let changes = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                       NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateGlass() }
            }
        }
        updateGlass()
    }

    /// An inactive window shows the material alone: glass there is a flat fill that ignores the tint, far brighter than the
    /// sidebar's in dark. Active as the material counts it: a panel over the window (the palette) takes the keys and leaves
    /// it main.
    private func updateGlass() {
        guard let window else { return }
        glass.isHidden = !(window.isKeyWindow || window.isMainWindow)
    }
}
