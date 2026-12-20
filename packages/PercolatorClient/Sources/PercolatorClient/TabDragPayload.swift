import Foundation
import PercolatorProtocol

/// A dragged tab's identity (#265): its session (host-qualified) and its surface's id. `Surface.id` alone repeats across
/// sessions (`.diff`, `.files`, `.home`), so every drag/reorder container keys tabs by this.
public struct TabDragID: Hashable, Sendable {
    public let session: SessionID
    public let surface: Surface.ID

    public init(session: SessionID, surface: Surface.ID) {
        self.session = session
        self.surface = surface
    }
}

/// What a dragged tab carries on the pasteboard (#265): the tab and the session it belongs to. Only this app reads it;
/// unknown keys are ignored and an unknown surface kind keeps its fields (`Surface`'s tolerant decode).
public struct TabDragPayload: Codable, Hashable, Sendable, Identifiable {
    public let session: SessionID
    public let surface: Surface

    public init(session: SessionID, surface: Surface) {
        self.session = session
        self.surface = surface
    }

    public var id: TabDragID { TabDragID(session: session, surface: surface.id) }
}

/// One tab move a drop asks for: `surface` to `region`, before `before` (nil: at the end).
public struct TabDropMove: Equatable, Sendable {
    public let surface: Surface
    public let region: LayoutRegion
    public let before: Surface?

    public init(surface: Surface, region: LayoutRegion, before: Surface?) {
        self.surface = surface
        self.region = region
        self.before = before
    }
}

/// The ONE drop rule for tab drags (#265), used by every handler (tab bar drop destination, tab bar reorder container,
/// workspace body/collapsed area, toolbar toggle). Pure.
public enum TabDropRouting {
    /// The moves a drop of `items` on `target` (before the tab bar slot `before`) asks of `session`, whose current layout
    /// is `layout`. Skipped: another session's tab (the same `.diff` id there would move this session's), a tab no longer
    /// open (closed mid-drag), a drop on its own region's body (the tab bar reorders, the body never does), and a tab
    /// `claim` refuses (another handler of the same drop took it: exactly one batch per drop). `before` resolves against
    /// the whole layout (`TabMove` appends when it isn't in the target region).
    public static func moves(
        _ items: [TabDragID], on target: TabDropTarget, before: TabDragID?, session: SessionID, layout: SessionLayout,
        claim: (Surface) -> Bool
    ) -> [TabDropMove] {
        let slot = before.flatMap { $0.session == session ? surface(withID: $0.surface, in: layout) : nil }
        var moves: [TabDropMove] = []
        for item in items where item.session == session {
            guard let surface = surface(withID: item.surface, in: layout) else { continue }
            if case .body(let region) = target, layout.region(of: surface) == region { continue }
            guard claim(surface) else { continue }
            moves.append(TabDropMove(surface: surface, region: target.region, before: slot))
        }
        return moves
    }

    /// What the source tab bar's reorder container does with a release. At runtime (VM-lane UI test, #265) SwiftUI hands
    /// a release to the reorder container the drag started in (`.end` when the pointer left the tab bar), unless the
    /// destination under it (another tab bar's, #450) performs it. So the live hover target
    /// (fed by the workspace's drop-session updates) decides: its own tab bar → the reorder; another zone → that zone;
    /// no zone → cancel. No live drag (state already cleared: watchdog, session or host switch) → the reorder SwiftUI
    /// reported only for a slot before a tab (`toEnd` false: the pointer was on this tab bar); a release at the tab bar's end is
    /// also what SwiftUI reports for every release off the tab bar, so without the live target it cancels rather than
    /// turn a cross-region drop into a move to the end. A drop on a blank tab bar while the drag lasts has target
    /// `.tabBar(region)` and still reorders to the end.
    public enum ReorderRelease: Equatable, Sendable {
        case reorder, redirect(TabDropTarget), cancel
    }

    public static func reorderRelease(in region: LayoutRegion, drag: TabDragState?, toEnd: Bool) -> ReorderRelease {
        guard let drag else { return toEnd ? .cancel : .reorder }
        guard let target = drag.target else { return .cancel }
        return target == .tabBar(region) ? .reorder : .redirect(target)
    }

    /// The open surface with `id` in any region of `layout`.
    public static func surface(withID id: Surface.ID, in layout: SessionLayout) -> Surface? {
        LayoutRegion.allCases.lazy.flatMap { layout.surfaces(in: $0) }.first { $0.id == id }
    }
}
