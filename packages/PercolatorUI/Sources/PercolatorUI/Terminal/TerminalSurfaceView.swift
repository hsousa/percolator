#if os(macOS)
import AppKit
import PercolatorClient
import SwiftUI

/// The terminal: SwiftTerm painting a `TerminalSession`'s output, with a spinner while it (re)connects for more than a moment (a re-attach on a session switch shows none). A solid content
/// surface (no glass). The caller hands it the shared session (`TerminalSessionRegistry`).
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
    /// `onOpenLink`: a ⌘-clicked web link (SwiftTerm's activation gesture), always reported with `commandDown: false`
    /// so it follows the link setting's primary target; nil opens it in the system browser.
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

struct TerminalRendererHost<Renderer: TerminalRendererView>: NSViewRepresentable {
    let session: TerminalSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    let fontFamily: String?
    let fontSize: Double
    let theme: TerminalTheme
    let linkHover: TerminalLinkHover

    /// The session the view is bound to, so a different one (the same view reused for another terminal) rebinds it, and
    /// the renderer this host shows.
    final class Coordinator {
        var session: TerminalSession
        var renderer: Renderer?
        init(_ session: TerminalSession) { self.session = session }
    }

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    /// The session's parked renderer when it has one (a warm terminal shown again keeps its screen: no replay, #635),
    /// else a new one. A parked renderer may still sit in its old host's container (SwiftUI tears that host down later):
    /// it leaves it here, so that teardown only drops an empty container.
    static func renderer(for session: TerminalSession) -> Renderer {
        guard let parked = session.unpark() as? Renderer else { return Renderer.make() }
        parked.removeFromSuperview()
        return parked
    }

    /// A container per host, never the renderer itself: the renderer outlives the host when parked, and a host's
    /// teardown must not reach a renderer another host shows by then.
    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        let view = Self.renderer(for: session)
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        context.coordinator.renderer = view
        view.wantsFocus = wantsFocus
        apply(to: view)
        linkHover.lookup = { [weak view] in view?.linkDestination(at: $0) }
        view.onScreenChange = { [linkHover] in linkHover.contentChanged() }
        container.addSubview(view)
        connect(view, to: session)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard let view = context.coordinator.renderer else { return }
        apply(to: view)
        guard context.coordinator.session !== session else { return }
        context.coordinator.session.unbind(view)
        context.coordinator.session = session
        connect(view, to: session)
        // The view's size hasn't changed, so it won't report it: tell the new session directly.
        let size = view.gridSize
        session.resize(cols: size.cols, rows: size.rows)
    }

    /// What every update hands the renderer; font and theme cost nothing when unchanged.
    private func apply(to view: Renderer) {
        view.onFocusGained = onFocusGained
        view.onOpenLink = onOpenLink
        view.apply(fontFamily: fontFamily, size: fontSize)
        view.apply(theme: theme)
    }

    /// Parked, not dropped: a running session keeps the renderer for the next `makeNSView` (its `stop` drops it). Its
    /// callbacks into this host's window go first (`makeNSView` sets them again), so a parked renderer keeps no window
    /// alive. A renderer another host took already is left alone.
    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) {
        guard let view = coordinator.renderer, view.superview === container else { return }
        coordinator.renderer = nil
        view.onFocusGained = nil
        view.onOpenLink = nil
        view.onScreenChange = nil
        coordinator.session.park(view)
    }

    /// Routes the view's keystrokes and size to `session` and binds it, which paints the view from the session's replay
    /// (or, for its parked view, what it missed). Weak: a parked view is held by its session.
    private func connect(_ view: Renderer, to session: TerminalSession) {
        view.onInput = { [weak session] data in session?.send(data) }
        view.onResize = { [weak session] cols, rows in session?.resize(cols: cols, rows: rows) }
        session.bind(view)
    }
}

/// A renderer the Mac host shows: an `NSView` driven only through `TerminalRenderer` (the UIKit host has its twin, #443).
@MainActor
protocol TerminalRendererView: NSView, TerminalRenderer {
    static func make() -> Self
}

/// The terminal engine the app shows today.
typealias SwiftTermHost = TerminalRendererHost<SwiftTermRenderer>
#endif
