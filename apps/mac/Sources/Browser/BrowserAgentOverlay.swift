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
        let badge = session.flatMap { session in
            BrowserDriverBadge(tab: session.browserTabs?.first { $0.id == key.tab }, session: session, providers: host.store.providers)
        }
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
        Label(badge.title, systemImage: badge.isHeld ? "hand.raised.fill" : "cursorarrow.motionlines")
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

/// The accent line and its fade inwards. It pulses on a repeating Core Animation, so the render server animates and the
/// main thread does nothing per frame (as `GlyphSpinnerArc`); under Reduce Motion it stands still. Never takes a click.
final class BrowserAgentGlowView: NSView {
    static let animationKey = "percolator.browser.agent-glow"
    static let depth: CGFloat = 16
    private static let lineWidth: CGFloat = 2
    var corners = RectangleCornerRadii() {
        didSet { if corners != oldValue { needsLayout = true } }
    }
    private let glow = CALayer()
    private let line = CAShapeLayer()
    private let fades = (0..<4).map { _ in CAGradientLayer() }
    private var reduceMotion = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(glow)
        glow.masksToBounds = true
        line.fillColor = nil
        line.lineWidth = Self.lineWidth * 2 // Its outer half is cut off: by the bounds, at a corner by the card.
        // Top, bottom, left, right (y points up): each fades from its edge inwards.
        let ends: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)), (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)),
            (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)), (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
        ]
        for (fade, end) in zip(fades, ends) {
            (fade.startPoint, fade.endPoint) = end
            glow.addSublayer(fade)
        }
        glow.addSublayer(line)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var isPulsing: Bool { glow.animation(forKey: Self.animationKey) != nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        applyColor()
        applyMotion()
    }

    override func layout() {
        super.layout()
        Self.withoutAnimation {
            glow.frame = bounds
            // y points up here, down in the shape: top and bottom swap.
            let path = UnevenRoundedRectangle(
                topLeadingRadius: corners.bottomLeading, bottomLeadingRadius: corners.topLeading,
                bottomTrailingRadius: corners.topTrailing, topTrailingRadius: corners.bottomTrailing,
                style: .circular // As the card's own corners.
            ).path(in: bounds).cgPath
            // No mask of its own at the corners: two antialiased edges on one curve let the page through between them.
            line.frame = bounds
            line.path = path
            let depth = min(Self.depth, bounds.width / 2, bounds.height / 2)
            let (across, up) = (bounds.width, bounds.height)
            fades[0].frame = CGRect(x: 0, y: up - depth, width: across, height: depth)
            fades[1].frame = CGRect(x: 0, y: 0, width: across, height: depth)
            fades[2].frame = CGRect(x: 0, y: 0, width: depth, height: up)
            fades[3].frame = CGRect(x: across - depth, y: 0, width: depth, height: up)
        }
    }

    /// The system may strip the animation while the view is out of a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyMotion()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            Self.withoutAnimation {
                line.strokeColor = accent.cgColor
                for fade in fades { fade.colors = [accent.withAlphaComponent(0.55).cgColor, accent.withAlphaComponent(0).cgColor] }
            }
        }
    }

    private func applyMotion() {
        if reduceMotion {
            glow.removeAnimation(forKey: Self.animationKey)
        } else if !isPulsing {
            let pulse = CABasicAnimation(keyPath: "opacity")
            (pulse.fromValue, pulse.toValue) = (1, 0.45)
            pulse.duration = 1.4
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.isRemovedOnCompletion = false
            glow.add(pulse, forKey: Self.animationKey)
        }
    }

    private static func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
