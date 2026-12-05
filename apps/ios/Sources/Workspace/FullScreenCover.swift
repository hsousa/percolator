import PercolatorUI
import SwiftUI
import UIKit

/// A simulator or browser tab full screen (#1266), presented by the tab's own view as a `fullScreenCover` (so it draws
/// the same stream): the content edge to edge on black, no status bar or system overlays. The controls are a floating
/// glass pill at the top (the tab's controls, then Exit): shown on entry and on a tap along the top edge, a three-finger
/// tap or a shake, hidden about 4 s later (PercolatorUI `FullScreenControls`), with a one-time hint the first time.
/// While hidden the pill stays laid out, invisible and untouchable, so a menu or popover opened from it isn't torn down
/// with it. VoiceOver keeps it shown (three-finger gestures are VoiceOver's) and its escape exits; a hardware keyboard
/// exits with Esc or ⌘↩.
struct FullScreenCover<Content: View, Controls: View>: View {
    /// The controls stay while this holds (the browser's address field is being edited).
    var holdsControls = false
    let exit: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let controls: Controls
    @State private var model = FullScreenControls(lifetime: FullScreenHint.lifetime, hintSeen: FullScreenHint.seen)
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            content.ignoresSafeArea()
            VStack(spacing: Spacing.s) {
                pill
                if model.showsHint {
                    Text("Tap the top edge for controls")
                        .font(.callout)
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, Spacing.s)
                        .glassEffect(in: .capsule)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("workspace.fullScreen.hint")
                        .transition(.opacity)
                }
            }
            .padding(.top, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .opacity(model.shown ? 1 : 0)
            .offset(y: model.shown ? 0 : -Spacing.l)
            // Hidden it stays in the accessibility tree (SwiftUI keeps its children there whatever the container says):
            // the cover's value says whether the controls show.
            .allowsHitTesting(model.shown)
            // Any touch on the pill counts as a use: another 4 s.
            .simultaneousGesture(TapGesture().onEnded { model.used() })
            keyboardExits
            topEdge
            WindowTap(touches: 3) { model.summon() }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.shown)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.showsHint)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.fullScreen")
        // Whether the controls show (the pill stays laid out while hidden: tests read this).
        .accessibilityValue(model.shown ? "controls" : "content")
        .accessibilityAction(.escape) { exit() }
        .onAppear {
            model.keepsShown = voiceOver || holdsControls
            model.enter()
            FullScreenHint.seen = model.hintSeen
        }
        .onDisappear { model.leave() }
        .onChange(of: voiceOver || holdsControls) { _, keeps in model.keepsShown = keeps }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in model.summon() }
    }

    /// A tap along the top edge while the controls hide shows them: the visible way back (three fingers and a shake don't
    /// exist in a simulator). A window recognizer beside the content's own touches, so the tap still reaches the page or
    /// device under it; the element only names it for VoiceOver and tests (it takes no touches itself).
    private var topEdge: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: Self.edgeHeight)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .background {
                WindowTap(touches: 1, topEdge: Self.edgeHeight) { if !model.shown { model.summon() } }
                    .frame(width: 0, height: 0)
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Show Controls"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.summon() }
            .accessibilityHidden(model.shown)
            .accessibilityIdentifier("workspace.fullScreen.edge")
    }

    static var edgeHeight: CGFloat { PaneBarMetrics.control / 2 }

    private var pill: some View {
        HStack(spacing: Spacing.s) {
            controls
            Button(action: exit) { PaneBarIcon(systemImage: "arrow.down.right.and.arrow.up.left") }
                .buttonStyle(.borderless)
                .glassEffect(.regular.interactive(), in: .capsule)
                .help(Text("Exit Full Screen"))
                .accessibilityLabel(Text("Exit Full Screen"))
                .accessibilityIdentifier("workspace.fullScreen.exit")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.fullScreen.controls")
    }

    /// Esc and ⌘↩ leave full screen whether the pill shows or not.
    private var keyboardExits: some View {
        ZStack {
            // Not while an address is typed: Esc there ends the edit only.
            Button("Exit Full Screen", action: exit).keyboardShortcut(.escape, modifiers: []).disabled(holdsControls)
            Button("Exit Full Screen", action: exit).keyboardShortcut(.return, modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
    }
}

/// Whether the one-time hint was shown: the standard defaults, memory only under `-UITesting` (each launch sees it).
/// Also the controls' lifetime.
@MainActor enum FullScreenHint {
    private static let key = "fullScreenHintSeen"
    private static let isUITesting = ProcessInfo.processInfo.arguments.contains("-UITesting")
    private static var testSeen = false
    /// The controls' time on screen; longer under `-UITesting` (a slow query must not miss them).
    static var lifetime: Duration { isUITesting ? .seconds(12) : FullScreenControls.defaultLifetime }

    static var seen: Bool {
        get { isUITesting ? testSeen : UserDefaults.standard.bool(forKey: key) }
        set {
            if isUITesting { testSeen = newValue } else { UserDefaults.standard.set(newValue, forKey: key) }
        }
    }
}

/// A tap with `touches` fingers anywhere in the window (or, with `topEdge`, within that many points of its top) while
/// this view is in it: a recognizer on the window itself, beside every view's own touch handling (the device's and the
/// page's touch layers still get their touches).
private struct WindowTap: UIViewRepresentable {
    let touches: Int
    var topEdge: CGFloat?
    let action: @MainActor () -> Void

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView(touches: touches, topEdge: topEdge)
        view.action = action
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) { view.action = action }

    final class InstallerView: UIView, UIGestureRecognizerDelegate {
        var action: (@MainActor () -> Void)?
        private let topEdge: CGFloat?
        private let recognizer: UITapGestureRecognizer
        private weak var installedOn: UIWindow?

        init(touches: Int, topEdge: CGFloat?) {
            self.topEdge = topEdge
            recognizer = UITapGestureRecognizer()
            super.init(frame: .zero)
            recognizer.addTarget(self, action: #selector(tapped))
            recognizer.numberOfTouchesRequired = touches
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            installedOn?.removeGestureRecognizer(recognizer)
            installedOn = window
            window?.addGestureRecognizer(recognizer)
        }

        @objc private func tapped() { action?() }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let topEdge, let window else { return true }
            return touch.location(in: window).y <= topEdge
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

extension Notification.Name {
    /// The device was shaken (posted by every window).
    static let deviceDidShake = Notification.Name("PercolatorDeviceDidShake")
}

extension UIWindow {
    /// A shake reaches the window through the responder chain unless a responder on the way takes it: posted for the
    /// full-screen controls (#1266).
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .deviceDidShake, object: self) }
        super.motionEnded(motion, with: event)
    }
}
