import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Over a page an agent drives (#1679) or the person holds (#1680), on This Mac and on a remote host: a badge that says who
/// has it, shows the agent and takes or hands back the page, and a glow around the edge while an agent drives. Only the badge
/// takes clicks. A leaf view: session changes never re-run the tab body.
struct BrowserAgentOverlay: View {
    let key: BrowserTabKey
    let scene: SceneModel
    let host: HostScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let session = host.store.session(key.session)
        let badge = BrowserDriverBadge(key: key, store: host.store)
        ZStack(alignment: .top) {
            // Fills the page, so the badge has an edge to sit at (alone it would be centred by the parent).
            Color.clear.allowsHitTesting(false)
            if let session, let badge {
                if !badge.isHeld {
                    BrowserAgentGlow(reduceMotion: reduceMotion)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
                BrowserAgentBadge(badge: badge, onHold: host.store.supportsBrowserHold ? { hold($0) } : nil) { agent in
                    Task { await WorkspaceActions(store: host.store, scene: scene).openAgentTab(agent, in: session) }
                }
                .padding(Spacing.m)
                .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: badge)
    }

    private func hold(_ held: Bool) {
        let (store, tab) = (host.store, key.tab)
        Task {
            do { try await store.setBrowserHeld(tab, held: held) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }
}

/// Opaque, with a light rim and a shadow, so it stands out on light and dark pages alike.
private struct BrowserAgentBadge: View {
    let badge: BrowserDriverBadge
    /// Takes the page (true) or hands it back; nil: the host's daemon is too old to hold one.
    let onHold: ((Bool) -> Void)?
    let onShow: (AgentID) -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            who
            if let onHold {
                Button { onHold(!badge.isHeld) } label: {
                    Text(badge.action)
                        .padding(.horizontal, Spacing.s)
                        .padding(.vertical, 2)
                        .background(Self.textColor.opacity(0.2), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(badge.actionHelp)
                .accessibilityIdentifier(badge.isHeld ? "browser-hand-back" : "browser-take-over")
            }
        }
        .font(.callout.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(Self.textColor)
        .padding(.leading, Spacing.m)
        .padding(.trailing, onHold == nil ? Spacing.m : Spacing.xs)
        .padding(.vertical, Spacing.xs)
        .background(Color.accentColor, in: .capsule)
        .overlay { Capsule().strokeBorder(.white.opacity(0.6), lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
    }

    @ViewBuilder private var who: some View {
        if let agent = badge.agent {
            Button { onShow(agent) } label: { label }
                .buttonStyle(.plain)
                .help("Show this agent")
                .accessibilityIdentifier("browser-agent-badge")
        } else {
            label
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("browser-agent-badge")
        }
    }

    private var label: some View {
        Label(badge.title, systemImage: badge.systemImage)
            .truncationMode(.middle)
            .contentShape(.rect)
    }

    private static var textColor: Color {
        guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return .white }
        return BrowserDriverBadge.prefersDarkText(
            red: accent.redComponent, green: accent.greenComponent, blue: accent.blueComponent) ? .black : .white
    }
}

/// Follows the card's corners where the page reaches them (`RegionCard`); square under the toolbar and by an inspector.
struct BrowserAgentGlow: View {
    let reduceMotion: Bool
    @State private var corners = RectangleCornerRadii()

    var body: some View {
        BrowserAgentGlowSurface(reduceMotion: reduceMotion, corners: corners)
            .onGeometryChange(for: RectangleCornerRadii.self) {
                $0.concentricCornerRadii ?? RectangleCornerRadii()
            } action: { corners = $0 }
    }
}

private struct BrowserAgentGlowSurface: NSViewRepresentable {
    let reduceMotion: Bool
    let corners: RectangleCornerRadii

    func makeNSView(context: Context) -> BrowserAgentGlowView { BrowserAgentGlowView() }
    func updateNSView(_ view: BrowserAgentGlowView, context: Context) {
        view.corners = corners
        view.update(reduceMotion: reduceMotion)
    }
}

/// Hosts `BrowserAgentGlowDrawing`; never takes a click.
final class BrowserAgentGlowView: NSView {
    var corners = RectangleCornerRadii() {
        didSet { if corners != oldValue { needsLayout = true } }
    }
    private let drawing = BrowserAgentGlowDrawing(yPointsUp: true)
    private var reduceMotion = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(drawing.layer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var isPulsing: Bool { drawing.isPulsing }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        applyColor()
        drawing.applyMotion(reduceMotion: reduceMotion)
    }

    override func layout() {
        super.layout()
        drawing.layout(in: bounds, corners: corners)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        drawing.applyMotion(reduceMotion: reduceMotion)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { drawing.apply(accent: NSColor.controlAccentColor.cgColor) }
    }
}
