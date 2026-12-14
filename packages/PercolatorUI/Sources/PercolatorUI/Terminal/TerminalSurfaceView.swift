#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PercolatorClient
import SwiftUI

/// The terminal: SwiftTerm painting a `TerminalSession`'s output, with a spinner while it (re)connects for more than a moment (a re-attach on a session switch shows none). A solid content
/// surface (no glass). The caller hands it the shared session (`TerminalSessionRegistry`). One view for both apps: only
/// the host differs (`TerminalRendererHost`, AppKit or UIKit), both driven by `TerminalHostBinding`.
public struct TerminalSurfaceView: View {
    let session: TerminalSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    let fontFamily: String?
    let fontSize: Double
    @State private var linkHover = TerminalLinkHover()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The window's appearance: the renderer's theme follows it (#336).
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// `fontFamily`/`fontSize`: the terminal font setting (`TerminalFontSetting`; nil family = system monospaced),
    /// re-applied on every update but assigned only when it changes. Nerd Font icons the font lacks come from the
    /// bundled fallback either way.
    /// `onOpenLink`: a ⌘-clicked (Mac) or tapped (iOS) web link, always reported with `commandDown: false` so it follows
    /// the link setting's primary target; nil opens it in the system browser.
    public init(
        session: TerminalSession, wantsFocus: Bool = false, onFocusGained: (() -> Void)? = nil,
        onOpenLink: ((URL, _ commandDown: Bool) -> Void)? = nil, fontFamily: String? = nil,
        fontSize: Double = TerminalFontSetting.defaultSize
    ) {
        self.session = session
        self.wantsFocus = wantsFocus
        self.onFocusGained = onFocusGained
        self.onOpenLink = onOpenLink
        self.fontFamily = fontFamily
        self.fontSize = fontSize
    }

    public var body: some View {
        ZStack {
            SwiftTermHost(
                session: session, wantsFocus: wantsFocus, onFocusGained: onFocusGained, onOpenLink: onOpenLink,
                fontFamily: fontFamily, fontSize: fontSize, theme: .system(TerminalTheme.Scheme(colorScheme), increasedContrast: contrast == .increased),
                linkHover: linkHover
            )
            // A pointer (Mac, iPad trackpad) shows where a link goes; touch has none.
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point): linkHover.moved(to: point)
                case .ended: linkHover.ended()
                }
            }
            switch session.phase {
            case .connecting, .reconnecting: DelayedProgressView().controlSize(.small)
            default: EmptyView()
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let destination = linkHover.destination {
                LinkDestinationBubble(destination: destination).transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: linkHover.destination)
        .background(.background)
    }
}

/// What both platform hosts do with a renderer: find or make it, hand it the host's settings, bind it to a session and
/// park it when the host goes. The hosts only add and remove views.
@MainActor
enum TerminalHostBinding<Renderer: TerminalRendererView> {
    /// The session's parked renderer when it has one (a warm terminal shown again keeps its screen: no replay, #635),
    /// else a new one. A parked renderer may still sit in its old host's container (SwiftUI tears that host down later):
    /// it leaves it here, so that teardown only drops an empty container.
    static func renderer(for session: TerminalSession) -> Renderer {
        guard let parked = session.unpark() as? Renderer else { return Renderer.make() }
        parked.removeFromSuperview()
        return parked
    }

    /// A new host's renderer set up: focus, settings and the link bubble's lookup.
    static func attach(
        _ view: Renderer, settings: TerminalHostSettings, linkHover: TerminalLinkHover
    ) {
        view.wantsFocus = settings.wantsFocus
        apply(settings, to: view)
        linkHover.lookup = { [weak view] in view?.linkDestination(at: $0) }
        view.onScreenChange = { [linkHover] in linkHover.contentChanged() }
    }

    /// What every update hands the renderer; font and theme cost nothing when unchanged.
    static func apply(_ settings: TerminalHostSettings, to view: Renderer) {
        view.onFocusGained = settings.onFocusGained
        view.onOpenLink = settings.onOpenLink
        view.apply(fontFamily: settings.fontFamily, size: settings.fontSize)
        view.apply(theme: settings.theme)
    }

    /// The same view shown for another session: unbound from the old one, bound to `session`, which is told the size
    /// directly (the view's size hasn't changed, so it won't report it).
    static func rebind(_ view: Renderer, from old: TerminalSession, to session: TerminalSession) {
        old.unbind(view)
        connect(view, to: session)
        let size = view.gridSize
        session.resize(cols: size.cols, rows: size.rows)
    }

    /// Parked, not dropped: a running session keeps the renderer for the next host (its `stop` drops it). Its callbacks
    /// into this host's window go first (the next host sets them again), so a parked renderer keeps no window alive. A
    /// renderer another host took already (`stillInside` false) is left alone.
    static func park(_ view: Renderer, stillInside: Bool, session: TerminalSession) -> Bool {
        guard stillInside else { return false }
        view.onFocusGained = nil
        view.onOpenLink = nil
        view.onScreenChange = nil
        session.park(view)
        return true
    }

    /// Routes the view's keystrokes and size to `session` and binds it, which paints the view from the session's replay
    /// (or, for its parked view, what it missed). Weak: a parked view is held by its session.
    static func connect(_ view: Renderer, to session: TerminalSession) {
        view.onInput = { [weak session] data in session?.send(data) }
        view.onResize = { [weak session] cols, rows in session?.resize(cols: cols, rows: rows) }
        session.bind(view)
    }
}

/// What a host hands its renderer on every update.
struct TerminalHostSettings {
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    let fontFamily: String?
    let fontSize: Double
    let theme: TerminalTheme
}

/// The session the host's view is bound to, so a different one (the same view reused for another terminal) rebinds
/// it, and the renderer the host shows.
@MainActor
final class TerminalHostCoordinator<Renderer: TerminalRendererView> {
    var session: TerminalSession
    var renderer: Renderer?
    init(_ session: TerminalSession) { self.session = session }
}

#if os(macOS)
struct TerminalRendererHost<Renderer: TerminalRendererView>: NSViewRepresentable {
    let session: TerminalSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    let fontFamily: String?
    let fontSize: Double
    let theme: TerminalTheme
    let linkHover: TerminalLinkHover

    typealias Binding = TerminalHostBinding<Renderer>

    private var settings: TerminalHostSettings {
        TerminalHostSettings(
            wantsFocus: wantsFocus, onFocusGained: onFocusGained, onOpenLink: onOpenLink, fontFamily: fontFamily,
            fontSize: fontSize, theme: theme
        )
    }

    func makeCoordinator() -> TerminalHostCoordinator<Renderer> { TerminalHostCoordinator(session) }

    static func renderer(for session: TerminalSession) -> Renderer { Binding.renderer(for: session) }

    /// A container per host, never the renderer itself: the renderer outlives the host when parked, and a host's
    /// teardown must not reach a renderer another host shows by then.
    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        let view = Binding.renderer(for: session)
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        context.coordinator.renderer = view
        Binding.attach(view, settings: settings, linkHover: linkHover)
        container.addSubview(view)
        Binding.connect(view, to: session)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard let view = context.coordinator.renderer else { return }
        Binding.apply(settings, to: view)
        guard context.coordinator.session !== session else { return }
        Binding.rebind(view, from: context.coordinator.session, to: session)
        context.coordinator.session = session
    }

    static func dismantleNSView(_ container: NSView, coordinator: TerminalHostCoordinator<Renderer>) {
        guard let view = coordinator.renderer else { return }
        if Binding.park(view, stillInside: view.superview === container, session: coordinator.session) { coordinator.renderer = nil }
    }
}

/// A renderer the Mac host shows: an `NSView` driven only through `TerminalRenderer`.
@MainActor
protocol TerminalRendererView: NSView, TerminalRenderer {
    static func make() -> Self
}
#else
struct TerminalRendererHost<Renderer: TerminalRendererView>: UIViewRepresentable {
    let session: TerminalSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    let fontFamily: String?
    let fontSize: Double
    let theme: TerminalTheme
    let linkHover: TerminalLinkHover

    typealias Binding = TerminalHostBinding<Renderer>

    private var settings: TerminalHostSettings {
        TerminalHostSettings(
            wantsFocus: wantsFocus, onFocusGained: onFocusGained, onOpenLink: onOpenLink, fontFamily: fontFamily,
            fontSize: fontSize, theme: theme
        )
    }

    func makeCoordinator() -> TerminalHostCoordinator<Renderer> { TerminalHostCoordinator(session) }

    /// A container per host (see the Mac host). The renderer fills it, so the grid follows the space SwiftUI leaves above
    /// the keyboard and its bar: SwiftTerm re-grids in `layoutSubviews` and the session gets the measured size.
    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: .zero)
        let view = Binding.renderer(for: session)
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        context.coordinator.renderer = view
        Binding.attach(view, settings: settings, linkHover: linkHover)
        container.addSubview(view)
        Binding.connect(view, to: session)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard let view = context.coordinator.renderer else { return }
        Binding.apply(settings, to: view)
        guard context.coordinator.session !== session else { return }
        Binding.rebind(view, from: context.coordinator.session, to: session)
        context.coordinator.session = session
    }

    static func dismantleUIView(_ container: UIView, coordinator: TerminalHostCoordinator<Renderer>) {
        guard let view = coordinator.renderer else { return }
        if Binding.park(view, stillInside: view.superview === container, session: coordinator.session) { coordinator.renderer = nil }
    }
}

/// A renderer the iOS host shows: a `UIView` driven only through `TerminalRenderer` (the Mac host's twin).
@MainActor
protocol TerminalRendererView: UIView, TerminalRenderer {
    static func make() -> Self
}
#endif

/// The terminal engine the apps show today.
typealias SwiftTermHost = TerminalRendererHost<SwiftTermRenderer>
