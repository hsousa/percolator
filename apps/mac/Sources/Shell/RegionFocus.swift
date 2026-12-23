import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// `LayoutRegion` by a name `NSView.LayoutRegion` doesn't shadow in `RegionFocusView`.
typealias WorkspaceRegion = LayoutRegion

/// Moves a window's keyboard focus between its regions (#1502).
@MainActor protocol RegionFocusing: AnyObject {
    /// A sheet holds the window's keyboard: no region can take it.
    var isBlocked: Bool { get }
    /// The window whose regions these are.
    var window: NSWindow? { get }
    /// Gives the keyboard to the focused surface (`SceneModel.focusedSurface`) once the window has drawn it.
    func followFocus()
}

/// Keeps the tinted region the one that takes the keys (#1502), whatever kind of tab it shows: a view taking first responder,
/// or a click in a region's body, focuses that region; the focused surface changing any other way (a tab chosen or opened,
/// ⌃⌘ + arrow, its region hidden, another session) moves the keyboard to it. A leaf: it alone re-runs on a focus change.
struct RegionFocusAnchor: View {
    let sessionID: SessionID
    let layout: SessionLayout
    let scene: SceneModel
    let store: DaemonStore
    let frames: TabDropFrames

    var body: some View {
        RegionFocusHost(
            sessionID: sessionID, focused: scene.focusedSurface(in: sessionID, layout: layout), scene: scene, store: store, frames: frames)
    }
}

private struct RegionFocusHost: NSViewRepresentable {
    let sessionID: SessionID
    let focused: Surface?
    let scene: SceneModel
    let store: DaemonStore
    let frames: TabDropFrames

    func makeNSView(context: Context) -> RegionFocusView {
        RegionFocusView(sessionID: sessionID, focused: focused, scene: scene, store: store, frames: frames)
    }

    func updateNSView(_ view: RegionFocusView, context: Context) {
        view.update(sessionID: sessionID, focused: focused, scene: scene, store: store, frames: frames)
    }

    static func dismantleNSView(_ view: RegionFocusView, coordinator: ()) { view.stop() }
}

/// A zero-size view at the origin of the workspace's row, so its coordinates are `TabDropFrames.space`'s; takes no event.
final class RegionFocusView: NSView, RegionFocusing {
    /// A surface still loading (a tree, a device, a panel) is asked again this often, this many times.
    static let retry: Duration = .milliseconds(250)
    static let attempts = 20

    private final class WeakView {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private var sessionID: SessionID
    private var focused: Surface?
    private var scene: SceneModel
    private var store: DaemonStore
    private var frames: TabDropFrames
    private let clock: any Clock<Duration>
    private var responderObservation: NSKeyValueObservation?
    private var monitor: Any?
    /// The region the mouse went down in: a drag from elsewhere that ends here is no click.
    private var pressed: WorkspaceRegion?
    /// The keyboard is about to follow a new focused surface: where it still is says nothing.
    private var isFollowing = false
    private var following: Task<Void, Never>?
    /// The view that had the keys last, to tell its removal from focus let go on purpose.
    private var lastResponder: WeakView?
    /// The view that had the keys last in each surface: coming back returns there (a page or its Web Inspector).
    private var lastViews: [Surface: WeakView] = [:]

    init(
        sessionID: SessionID, focused: Surface?, scene: SceneModel, store: DaemonStore, frames: TabDropFrames,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.sessionID = sessionID
        self.focused = focused
        self.scene = scene
        self.store = store
        self.frames = frames
        self.clock = clock
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Like SwiftUI's space.
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(sessionID: SessionID, focused: Surface?, scene: SceneModel, store: DaemonStore, frames: TabDropFrames) {
        let changed = self.sessionID != sessionID || self.focused != focused
        self.sessionID = sessionID
        self.focused = focused
        self.scene = scene
        self.store = store
        self.frames = frames
        if window != nil { scene.regionFocus = self }
        if changed { follow(chosen: false) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        scene.regionFocus = self
        responderObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            // Read on the next turn: the change may come from inside a SwiftUI update.
            Task { @MainActor in self?.responderChanged() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.mouse(event)
            return event
        }
    }

    func stop() {
        responderObservation = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        following?.cancel()
        following = nil
        isFollowing = false
        if scene.regionFocus === self { scene.regionFocus = nil }
    }

    var isBlocked: Bool { window?.attachedSheet != nil }

    private var session: Session? { store.session(sessionID) }

    // MARK: Where the keys are

    private enum Keyboard: Equatable {
        case region(WorkspaceRegion)
        /// The window itself: no view takes the keys.
        case nowhere
        /// A view across the regions: SwiftUI's own focus somewhere inside.
        case swiftUI
        /// The sidebar, the toolbar.
        case outside
    }

    private func keyboard(in cards: [WorkspaceRegion: CGRect]) -> Keyboard {
        guard let view = window?.firstResponder as? NSView else { return .nowhere }
        if let region = region(of: view, in: cards) { return .region(region) }
        let shown = convert(Self.shown(view), from: view)
        return cards.values.contains { $0.intersects(shown) } ? .swiftUI : .outside
    }

    /// `view`'s part on screen. Within its bounds: `visibleRect` alone goes past them in a view that doesn't clip (macOS 14).
    private static func shown(_ view: NSView) -> CGRect { view.visibleRect.intersection(view.bounds) }

    /// The region `view`'s visible part is in.
    private func region(of view: NSView, in cards: [WorkspaceRegion: CGRect]) -> WorkspaceRegion? {
        RegionNavigation.region(holding: convert(Self.shown(view), from: view), in: cards)
    }

    // MARK: The focused region follows the keys

    /// Focus outside every region (the sidebar, nothing) changes nothing: the last region stays the focused one. The keys'
    /// view gone (its tab closed, its region hidden): the focused surface gets them.
    func responderChanged() {
        let last = lastResponder
        lastResponder = (window?.firstResponder as? NSView).map(WeakView.init)
        guard !isFollowing, let window, let session else { return }
        switch keyboard(in: frames.cards(for: session.effectiveLayout)) {
        case .region(let region):
            following?.cancel()
            scene.focusEntered(region, in: session)
            if let view = window.firstResponder as? NSView, Self.takesKeys(view), let surface = scene.selection(in: session)[region] {
                lastViews[surface] = WeakView(view)
            }
        case .nowhere:
            if let last, last.view?.window !== window { follow(chosen: false) }
        case .swiftUI, .outside:
            break
        }
    }

    private func mouse(_ event: NSEvent) {
        guard let window, event.window === window, let session else { return }
        let region = bodyRegion(at: convert(event.locationInWindow, from: nil), in: session.effectiveLayout)
        guard event.type == .leftMouseUp else { return pressed = region }
        defer { pressed = nil }
        guard let region, region == pressed else { return }
        let focus = scene.rememberedFocus(in: sessionID)
        // Once the click did its work: a tab it opened keeps the focus it claimed.
        Task { @MainActor [weak self] in self?.clicked(region, rememberedAtClick: focus) }
    }

    /// The region whose body (its tab bar left out: a tab's click selects it) is at `point`.
    func bodyRegion(at point: CGPoint, in layout: SessionLayout) -> WorkspaceRegion? {
        let bodies = frames.cards(for: layout).mapValues { card in
            CGRect(x: card.minX, y: card.minY + TabDropFrames.stripHeight, width: card.width, height: max(0, card.height - TabDropFrames.stripHeight))
        }
        return RegionNavigation.region(at: point, in: bodies)
    }

    /// A click in the region focused already only takes the keys back from outside (the sidebar): with none there, its surface
    /// let them go on purpose (a question card's own keys).
    func clicked(_ region: WorkspaceRegion, rememberedAtClick: Surface?) {
        guard let session, !isBlocked, scene.rememberedFocus(in: sessionID) == rememberedAtClick else { return }
        let layout = session.effectiveLayout
        if scene.focusedRegion(in: sessionID, layout: layout) == region {
            guard keyboard(in: frames.cards(for: layout)) == .outside else { return }
        } else {
            scene.focusEntered(region, in: session)
        }
        followFocus()
    }

    // MARK: The keys follow the focused surface

    func followFocus() { follow(chosen: true) }

    /// `chosen`: the person picked the surface; otherwise the keys leave neither the sidebar nor SwiftUI's own focus.
    private func follow(chosen: Bool) {
        // A chosen surface's move, not started yet, reads the newest one.
        if isFollowing, !chosen { return }
        following?.cancel()
        isFollowing = true
        following = Task { @MainActor [weak self, clock] in
            var attempt = 0
            while attempt < Self.attempts {
                guard !Task.isCancelled, let self else { return }
                self.isFollowing = false
                if self.isBlocked {
                    // The sheet has the keys: they move once it is gone.
                } else if self.giveKeyboard(chosen: chosen, isRetry: attempt > 0) {
                    return
                } else {
                    attempt += 1
                }
                try? await clock.sleep(for: Self.retry)
            }
        }
    }

    /// Moves first responder into the focused surface: the view that had the keys there last, else its largest one that
    /// takes them, else through `surfaceFocusRequest`. Until one does the keys go nowhere rather than to a region that isn't
    /// tinted. False: ask again.
    private func giveKeyboard(chosen: Bool, isRetry: Bool) -> Bool {
        guard let window, let content = window.contentView, let session, let surface = scene.focusedSurface(in: session) else { return true }
        content.layoutSubtreeIfNeeded()
        let layout = session.effectiveLayout
        let cards = frames.cards(for: layout)
        let target = scene.focusedRegion(in: sessionID, layout: layout)
        let current = keyboard(in: cards)
        // Something took the keys meanwhile: the surface itself, or the person elsewhere.
        if isRetry, current != .nowhere { return true }
        if current == .region(target) { return true }
        if !chosen, current == .outside || current == .swiftUI { return true }
        // A pending request's card takes the keys while no field has them (`PendingShortcuts`).
        if case .agent(let agent) = surface, session.firstPendingRequest?.agent == agent {
            window.makeFirstResponder(nil)
            return true
        }
        if surface != .diff, let view = keyView(of: surface, in: content, region: target, cards: cards) {
            return window.makeFirstResponder(view)
        }
        if current != .swiftUI { window.makeFirstResponder(nil) }
        scene.requestSurfaceFocus(surface)
        return false
    }

    /// The view of `surface` in `region` to give the keys: a terminal, page, editor, composer or list, never a field or
    /// button of its toolbar.
    private func keyView(
        of surface: Surface, in content: NSView, region target: WorkspaceRegion, cards: [WorkspaceRegion: CGRect]
    ) -> NSView? {
        if let last = lastViews[surface]?.view, last.window === window, !last.isHiddenOrHasHiddenAncestor, Self.takesKeys(last),
           region(of: last, in: cards) == target { return last }
        var best: (view: NSView, area: CGFloat)?
        var pending = [content]
        while let view = pending.popLast() {
            if view.isHidden { continue }
            pending += view.subviews
            guard Self.takesKeys(view), !Self.isInspector(view), region(of: view, in: cards) == target else { continue }
            let shown = Self.shown(view)
            let area = shown.width * shown.height
            if area > best?.area ?? 0 { best = (view, area) }
        }
        return best?.view
    }

    private static func takesKeys(_ view: NSView) -> Bool {
        guard view.acceptsFirstResponder, !(view is NSScrollView), !(view is NSClipView) else { return false }
        if let text = view as? NSTextView, text.isFieldEditor { return false }
        return view is NSTableView || !(view is NSControl)
    }

    /// A browser tab's docked Web Inspector: the page is the tab's own, however small.
    static func isInspector(_ view: NSView) -> Bool {
        (view as? BrowserSurfaceView)?.model.key.surface == .inspector || (view as? BrowserRemoteSurfaceView)?.surface == .inspector
    }
}
