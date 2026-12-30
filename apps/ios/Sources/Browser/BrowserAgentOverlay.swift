import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// The glow around a page an agent drives (#1681), and whether the page shows at all (its video, not "Reconnecting…" or an
/// ended stream, nor a blank tab's servers): the badge follows that too. A leaf view, inside the media view so it reaches the page's edges.
struct BrowserTabAgentGlow: View {
    let media: BrowserMediaSession
    let key: BrowserTabKey
    let store: DaemonStore
    @Binding var pageShows: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shows = shows
        let glows = shows && BrowserDriverBadge(key: key, store: store)?.isHeld == false
        ZStack {
            Color.clear
            if glows {
                BrowserAgentGlow(reduceMotion: reduceMotion).transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: glows)
        .onChange(of: shows, initial: true) { _, shows in pageShows = shows }
        // Never `onDisappear`: a stray one (#1194) would leave a page that shows without its badge.
        .whileInWindow { attached in pageShows = attached && self.shows }
    }

    private var shows: Bool {
        let tab = store.session(key.session)?.browserTabs?.first { $0.id == key.tab }
        guard !BrowserDaemonTabURL.showsEmptyState(tab) else { return false }
        return BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture) == .none || BrowserTestPage.shows
    }
}

/// Over a page an agent drives or the person holds (#1681, as the Mac's): who has it, a tap to the agent, Take Over and Hand
/// Back. Laid out in the safe area, never in the media view. A leaf view: session changes never re-run the tab's body.
struct BrowserTabAgentBadge: View {
    let key: BrowserTabKey
    let store: DaemonStore
    let pageShows: Bool
    let report: @MainActor (String) -> Void
    let showAgent: @MainActor (AgentID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let badge = pageShows ? BrowserDriverBadge(key: key, store: store) : nil
        ZStack {
            if let badge {
                BrowserAgentBadge(badge: badge, onHold: store.supportsBrowserHold ? { hold($0) } : nil, onShow: showAgent)
                    .padding(Spacing.s)
                    .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: badge)
    }

    private func hold(_ held: Bool) {
        let (store, tab, report) = (store, key.tab, report)
        Task {
            do { try await store.setBrowserHeld(tab, held: held) } catch { report(ErrorMessage.text(for: error)) }
        }
    }
}

/// Opaque, with a light rim and a shadow, so it stands out on light and dark pages alike. One row where it fits, else (large
/// text, a long name, a split's half) the button goes below the text.
private struct BrowserAgentBadge: View {
    let badge: BrowserDriverBadge
    /// Takes the page (true) or hands it back; nil: the host's daemon is too old to hold one.
    let onHold: ((Bool) -> Void)?
    let onShow: @MainActor (AgentID) -> Void
    @Environment(\.self) private var environment

    var body: some View {
        let textColor = textColor
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.s) {
                who.lineLimit(1)
                holdButton(textColor)
            }
            .padding(.leading, Spacing.m)
            .padding(.trailing, onHold == nil ? Spacing.m : Spacing.xs)
            VStack(spacing: 0) {
                who.lineLimit(2).multilineTextAlignment(.center)
                holdButton(textColor)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs)
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(textColor)
        .background { shape.fill(Color.accentColor).shadow(color: .black.opacity(0.35), radius: 4, y: 1) }
        .overlay { shape.strokeBorder(.white.opacity(0.6), lineWidth: 1).allowsHitTesting(false) }
        // Between its buttons too, a touch is the badge's, never the page's.
        .contentShape(shape)
        .onTapGesture {}
        .accessibilityElement(children: .contain)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: PaneBarMetrics.control / 2) }

    @ViewBuilder private var who: some View {
        if let agent = badge.agent {
            Button { onShow(agent) } label: { label }
                .buttonStyle(.plain)
                .help(Text("Show this agent"))
                .accessibilityIdentifier("browser-agent-badge")
        } else {
            label
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("browser-agent-badge")
        }
    }

    private var label: some View {
        Label(badge.title, systemImage: badge.systemImage)
            .truncationMode(.middle)
            .frame(minHeight: PaneBarMetrics.control)
            .contentShape(.rect)
    }

    @ViewBuilder private func holdButton(_ textColor: Color) -> some View {
        if let onHold {
            Button { onHold(!badge.isHeld) } label: {
                Text(badge.action)
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs)
                    .background(textColor.opacity(0.2), in: .capsule)
                    .frame(minHeight: PaneBarMetrics.control)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(Text(badge.actionHelp))
            .accessibilityIdentifier(badge.isHeld ? "browser-hand-back" : "browser-take-over")
        }
    }

    private var textColor: Color {
        let accent = Color.accentColor.resolve(in: environment)
        return BrowserDriverBadge.prefersDarkText(red: Double(accent.red), green: Double(accent.green), blue: Double(accent.blue))
            ? .black : .white
    }
}

private struct BrowserAgentGlow: UIViewRepresentable {
    let reduceMotion: Bool

    func makeUIView(context: Context) -> BrowserAgentGlowUIView { BrowserAgentGlowUIView() }
    func updateUIView(_ view: BrowserAgentGlowUIView, context: Context) { view.update(reduceMotion: reduceMotion) }
}

/// Hosts `BrowserAgentGlowDrawing`, following the screen's or window's corners it reaches; never takes a touch.
final class BrowserAgentGlowUIView: UIView {
    private let drawing = BrowserAgentGlowDrawing(yPointsUp: false)
    private var reduceMotion = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        cornerConfiguration = .corners(radius: .containerConcentric())
        layer.addSublayer(drawing.layer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: Self, _) in
            view.applyColor()
        }
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var isPulsing: Bool { drawing.isPulsing }

    func update(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        drawing.applyMotion(reduceMotion: reduceMotion)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let corners = RectangleCornerRadii(
            topLeading: effectiveRadius(corner: .topLeft), bottomLeading: effectiveRadius(corner: .bottomLeft),
            bottomTrailing: effectiveRadius(corner: .bottomRight), topTrailing: effectiveRadius(corner: .topRight))
        drawing.layout(in: bounds, corners: corners, scale: traitCollection.displayScale)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        drawing.applyMotion(reduceMotion: reduceMotion)
    }

    private func applyColor() {
        drawing.apply(accent: UIColor(Color.accentColor).resolvedColor(with: traitCollection).cgColor)
    }
}

/// UI tests' fixtures send no video: with `-PercolatorUITestBrowserPage` (DEBUG, under `-UITesting`) a page counts as shown.
enum BrowserTestPage {
    #if DEBUG
    static let shows = ["-UITesting", "-PercolatorUITestBrowserPage"].allSatisfy(ProcessInfo.processInfo.arguments.contains)
    #else
    static let shows = false
    #endif
}
