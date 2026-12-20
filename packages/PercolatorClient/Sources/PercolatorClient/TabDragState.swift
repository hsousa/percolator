import CoreGraphics
import Foundation
import PercolatorProtocol

/// A tab drag in progress in one window (#265): what is dragged, from where, and what it would drop onto now.
/// Client-only and transient: never persisted, never in `ClientSceneState`.
public struct TabDragState: Equatable, Sendable {
    public var surface: Surface
    public var sourceRegion: LayoutRegion
    public var target: TabDropTarget?
    /// The pointer in workspace coordinates (`TabDropGeometry`'s space); nil while it is outside the workspace (or over
    /// a toolbar toggle, which reports itself through `hover`).
    public var pointer: CGPoint?

    public init(surface: Surface, sourceRegion: LayoutRegion, target: TabDropTarget? = nil, pointer: CGPoint? = nil) {
        self.surface = surface
        self.sourceRegion = sourceRegion
        self.target = target
        self.pointer = pointer
    }

    /// The pointer moved (nil: it left the workspace): re-targets from the live geometry.
    public mutating func move(to point: CGPoint?, in geometry: TabDropGeometry) {
        pointer = point
        target = point.flatMap { TabDropZone.target(at: $0, in: geometry) }
    }

    /// A target that reports itself (a toolbar toggle, outside the workspace's coordinates); nil when it is left.
    public mutating func hover(_ target: TabDropTarget?) {
        pointer = nil
        self.target = target
    }

    /// The pointer left the workspace (e.g. up from a tab bar into the toolbar): no target, unless a toolbar toggle
    /// already reports itself (its enter can arrive before the tab bar's exit).
    public mutating func leaveWorkspace() {
        if case .toggle = target { return }
        pointer = nil
        target = nil
    }
}

/// Cancel safety net for a tab drag: SwiftUI's drag session reports its end, but a missed end must never leave the
/// drag (and its overlay) up. Ticked every `interval` with whether the primary mouse button is down; a drag can't
/// outlive the button, so two released ticks in a row end it (one could race the drop's own end).
public struct TabDragWatchdog: Sendable {
    public static let interval: Duration = .milliseconds(250)
    private var releasedTicks = 0

    public init() {}

    /// True when the drag is over.
    public mutating func tick(mouseDown: Bool) -> Bool {
        releasedTicks = mouseDown ? 0 : releasedTicks + 1
        return releasedTicks >= 2
    }
}

/// One drop, one move: SwiftUI may hand the same drop to a tab bar's reorder container, its drop destination and the
/// workspace's, so the first handler claims the surface and a second claim within `window` is refused.
///
/// Tradeoff: a time window, since a drop's handlers can't be told apart from a new drop. The window holds a genuine
/// re-drag of the same tab only when nothing resets it: this window's `SceneModel` resets the latch whenever one of
/// its tab bars starts a drag (`reset()`, the button is down, so never between one drop's handlers). Only a re-drag
/// started in another window and dropped here within `window` of the last drop of that tab is refused (dropped, the
/// person drags again).
public struct TabDropLatch: Sendable {
    public static let window: TimeInterval = 1
    private var claims: [Surface: Date] = [:]

    public init() {}

    /// A new drag began: earlier drops' claims no longer stand.
    public mutating func reset() { claims = [:] }

    public mutating func claim(_ surface: Surface, now: Date = Date()) -> Bool {
        claims = claims.filter { now.timeIntervalSince($0.value) < Self.window }
        guard claims[surface] == nil else { return false }
        claims[surface] = now
        return true
    }
}
