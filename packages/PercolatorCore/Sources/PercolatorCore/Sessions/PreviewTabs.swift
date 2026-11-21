import Foundation
import PercolatorProtocol

/// A session's file preview tabs (#475, ADR 0004): what `preview.open` does, which tabs a layout `closeTab` removes, and
/// what a loaded session keeps. Pure: `StateStore` persists the result and publishes it once. `path` arrives already
/// checked by the read scope and in its stored form (`FileService.previewPath`), so equal strings are the same file.
enum PreviewTabs {
    static let maxTabs = 32

    /// The tab already on `path` (placed at the end of the `openingRegion` for `named` if the layout lacks it, else left where it is), else a new
    /// tab `newID` (≤ `maxTabs`). The tab's region is un-collapsed.
    static func open(
        path: String, region named: LayoutRegion?, in session: Session, newID: PreviewTabID, isHome: Bool
    ) throws -> (session: Session, tab: PreviewTab) {
        var result = session
        var tabs = session.previewTabs ?? []
        let tab: PreviewTab
        if let existing = tabs.first(where: { $0.path == path }) {
            tab = existing
        } else {
            guard tabs.count < maxTabs else {
                throw ProtocolError(code: .invalidRequest, message: "A session holds at most \(maxTabs) file previews")
            }
            tab = PreviewTab(id: newID, path: path)
            tabs.append(tab)
            result.previewTabs = tabs
        }
        let surface = Surface.preview(tab.id)
        var layout = session.effectiveLayout
        let target: LayoutRegion
        if let placed = layout.region(of: surface) {
            target = placed
        } else {
            // #666: siblings, else `named`, else side (`SessionLayout.openingRegion`).
            target = layout.openingRegion(for: surface, named: named)
            layout = try LayoutEngine.apply(.openTab(surface, in: target, at: nil), to: layout, in: result, isHome: isHome)
        }
        if layout.isCollapsed(target) {
            layout = try LayoutEngine.apply(.setCollapsed(target, false), to: layout, in: result, isHome: isHome)
        }
        if layout != session.effectiveLayout { result.layout = layout }
        return (result, tab)
    }

    /// The tabs left after `ops`: one a `closeTab` closed is removed unless the batch's resulting `layout` shows it
    /// again. Nil when none is left.
    static func removingClosed(by ops: [LayoutOp], from session: Session, layout: SessionLayout) -> [PreviewTab]? {
        let closed = Set(ops.compactMap { op -> PreviewTabID? in
            if case .closeTab(.preview(let id)) = op { return id }
            return nil
        })
        guard !closed.isEmpty, let tabs = session.previewTabs else { return session.previewTabs }
        let kept = tabs.filter { !closed.contains($0.id) || layout.region(of: .preview($0.id)) != nil }
        return kept.isEmpty ? nil : kept
    }

    /// A session as loaded from disk: tabs its effective layout doesn't place are dropped (an older daemon or a hand edit
    /// lost them), then preview surfaces whose tab is gone. Nothing else changes.
    static func loaded(_ session: Session) -> Session {
        let layout = session.effectiveLayout
        var result = session
        let placed = (session.previewTabs ?? []).filter { layout.region(of: .preview($0.id)) != nil }
        result.previewTabs = placed.isEmpty ? nil : placed
        if let stored = session.layout { result.layout = stored.reconciled(from: session, to: result) }
        return result
    }
}
