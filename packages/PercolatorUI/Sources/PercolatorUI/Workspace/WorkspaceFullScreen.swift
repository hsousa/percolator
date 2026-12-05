import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Full screen (#1266, iOS): a simulator or browser tab as a `fullScreenCover` over the workspace, local to this device
/// (`WorkspaceViewState.fullScreen`); the daemon layout is never written, so leaving shows what was shown before.
extension WorkspacePresentation {
    /// The tabs that go full screen: the simulator (frameless) and the browser (the host's viewport scaled).
    public static func offersFullScreen(_ surface: Surface) -> Bool {
        switch surface {
        case .simulator, .browser: true
        default: false
        }
    }

    /// The title menu's Full Screen for `pane` (a split's half, or nil = the one pane): its tab, when it goes full screen.
    public func fullScreenSurface(for pane: SplitSide?) -> Surface? {
        surface(in: pane).flatMap { Self.offersFullScreen($0) ? $0 : nil }
    }

    public func offersFullScreen(for pane: SplitSide?) -> Bool { fullScreenSurface(for: pane) != nil }

    /// The full-screen tab while a pane still shows it (its view presents the cover); nil once it closed (here or on
    /// another device) or its pane moved to another tab (the cover went with the view: never back on its own later).
    public func fullScreenKept(_ surface: Surface?) -> Surface? {
        guard let surface, Self.offersFullScreen(surface), layout.region(of: surface) != nil,
              self.surface(in: nil) == surface || split?.right == surface else { return nil }
        return surface
    }
}

/// The full-screen controls (#1266): a floating pill shown on entry and on a tap on the top edge, a three-finger tap or a
/// shake, hidden again `lifetime` (4 s) after it was shown or last used, so the whole screen goes to the content. The
/// first entry also shows the one-time hint (`hintSeen` then stays true: the host stores it). While `keepsShown`
/// (VoiceOver, which owns three-finger gestures; an address being typed) they never hide.
@MainActor @Observable public final class FullScreenControls {
    public static let defaultLifetime: Duration = .seconds(4)

    public private(set) var shown = false
    public private(set) var showsHint = false
    public private(set) var hintSeen: Bool
    public var keepsShown = false {
        didSet {
            guard keepsShown != oldValue, entered else { return }
            if keepsShown {
                hideTask?.cancel()
                shown = true
            } else {
                scheduleHide()
            }
        }
    }

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let lifetime: Duration
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored private var entered = false

    public init(clock: any Clock<Duration> = ContinuousClock(), lifetime: Duration = defaultLifetime, hintSeen: Bool) {
        self.clock = clock
        self.lifetime = lifetime
        self.hintSeen = hintSeen
    }

    /// The cover came up: controls (and the first time, the hint) for `lifetime`.
    public func enter() {
        entered = true
        showsHint = !hintSeen
        hintSeen = true
        show()
        // Its own time: the controls may stay (VoiceOver), the hint never does.
        if showsHint { hintTask = after(lifetime) { $0.showsHint = false } }
    }

    /// A tap on the top edge, a three-finger tap or a shake.
    public func summon() {
        guard entered else { return }
        show()
    }

    /// A control was used: the controls stay another `lifetime`. Hidden ones stay hidden.
    public func used() {
        guard entered, shown else { return }
        scheduleHide()
    }

    /// The cover went: nothing hides later.
    public func leave() {
        entered = false
        hideTask?.cancel()
        hideTask = nil
        hintTask?.cancel()
        hintTask = nil
    }

    private func show() {
        shown = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = nil
        guard !keepsShown else { return }
        hideTask = after(lifetime) { controls in
            controls.shown = false
            controls.showsHint = false
        }
    }

    private func after(_ delay: Duration, _ change: @escaping @MainActor (FullScreenControls) -> Void) -> Task<Void, Never> {
        let clock = clock
        return Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            change(self)
        }
    }
}
