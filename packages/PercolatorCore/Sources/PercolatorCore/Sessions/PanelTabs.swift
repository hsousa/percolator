import Foundation
import PercolatorProtocol

/// A session's panel tabs (#1416, ADR 0050): what `panel.open` and `panel.setState` do, which tabs a layout `closeTab`
/// removes, and what a loaded session keeps. Pure: `StateStore` persists the result and publishes it once. Which panel a
/// name runs, and whether it may run, is the runner's (#1417): a tab stores only the name, the opener's props and the
/// toolbar's values.
enum PanelTabs {
    /// The tab already on `panel` with the same `props` (placed at the end of the `openingRegion` for `named` if the layout
    /// lacks it, else left where it is), else a new tab `newID` (≤ `PanelTab.maxTabs`). The tab's region is un-collapsed.
    static func open(
        panel: String, props: [String: JSONValue]?, region named: LayoutRegion?, in session: Session, newID: PanelTabID
    ) throws -> (session: Session, tab: PanelTab) {
        try validate(name: panel)
        let props = props?.isEmpty == true ? nil : props
        if let props, !PanelTab.fits(props) {
            throw ProtocolError(code: .invalidRequest, message: "A panel's props hold at most \(PanelTab.maxJSONBytes) bytes")
        }
        var result = session
        var tabs = session.panelTabs ?? []
        let tab: PanelTab
        if let existing = tabs.first(where: { $0.panel == panel && $0.props == props }) {
            tab = existing
        } else {
            guard tabs.count < PanelTab.maxTabs else {
                throw ProtocolError(code: .invalidRequest, message: "A session holds at most \(PanelTab.maxTabs) panels")
            }
            tab = PanelTab(id: newID, panel: panel, props: props)
            tabs.append(tab)
            result.panelTabs = tabs
        }
        let surface = Surface.panel(tab.id)
        var layout = session.effectiveLayout
        let target: LayoutRegion
        if let placed = layout.region(of: surface) {
            target = placed
        } else {
            target = layout.openingRegion(for: surface, named: named)
            layout = try LayoutEngine.apply(.openTab(surface, in: target, at: nil), to: layout, in: result)
        }
        if layout.isCollapsed(target) {
            layout = try LayoutEngine.apply(.setCollapsed(target, false), to: layout, in: result)
        }
        if layout != session.effectiveLayout { result.layout = layout }
        return (result, tab)
    }

    /// The session (and the tab) with tab `id`'s toolbar values replaced by `state` (an empty map clears them). Unknown tab `notFound`;
    /// over `PanelTab.maxJSONBytes` `invalidRequest`.
    static func setState(_ state: [String: JSONValue], of id: PanelTabID, in session: Session) throws -> (session: Session, tab: PanelTab) {
        guard var tabs = session.panelTabs, let index = tabs.firstIndex(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No such panel \(id) in this session")
        }
        guard PanelTab.fits(state) else {
            throw ProtocolError(code: .invalidRequest, message: "A panel's state holds at most \(PanelTab.maxJSONBytes) bytes")
        }
        tabs[index].state = state.isEmpty ? nil : state
        var result = session
        result.panelTabs = tabs
        return (result, tabs[index])
    }

    /// The session with the person's `columns` of table `table` in tab `id` (#1567); nil or empty ones are dropped, so the table is
    /// as its program declares it. Unknown tab `notFound`; a table without a name, or all of the tab's tables over
    /// `PanelTab.maxJSONBytes`, `invalidRequest`.
    static func setColumns(_ columns: PanelTableColumns?, of table: String, in id: PanelTabID, in session: Session) throws -> Session {
        guard var tabs = session.panelTabs, let index = tabs.firstIndex(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No such panel \(id) in this session")
        }
        guard !table.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "That isn't a table's id") }
        var tables = tabs[index].tables ?? [:]
        tables[table] = columns.flatMap { $0.isEmpty ? nil : $0 }
        guard PanelTab.fits(tables: tables) else {
            throw ProtocolError(code: .invalidRequest, message: "A panel's columns hold at most \(PanelTab.maxJSONBytes) bytes")
        }
        tabs[index].tables = tables.isEmpty ? nil : tables
        var result = session
        result.panelTabs = tabs
        return result
    }

    /// The session with tab `id`'s manifest title and symbol, and (when `setsBadge`) its tree's badge (#1419). Unknown tab
    /// `notFound`.
    static func setFacets(
        of id: PanelTabID, in session: Session, title: String?, symbol: String?, badge: PanelBadge?, setsBadge: Bool
    ) throws -> Session {
        guard var tabs = session.panelTabs, let index = tabs.firstIndex(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No such panel \(id) in this session")
        }
        tabs[index].title = title
        tabs[index].symbol = symbol
        if setsBadge { tabs[index].badge = badge }
        var result = session
        result.panelTabs = tabs
        return result
    }

    /// The tabs left after `ops`: one a `closeTab` closed is removed unless the batch's resulting `layout` shows it again.
    /// Nil when none is left.
    static func removingClosed(by ops: [LayoutOp], from session: Session, layout: SessionLayout) -> [PanelTab]? {
        let closed = Set(ops.compactMap { op -> PanelTabID? in
            if case .closeTab(.panel(let id)) = op { return id }
            return nil
        })
        guard !closed.isEmpty, let tabs = session.panelTabs else { return session.panelTabs }
        let kept = tabs.filter { !closed.contains($0.id) || layout.region(of: .panel($0.id)) != nil }
        return kept.isEmpty ? nil : kept
    }

    /// A session as loaded from disk: tabs its effective layout doesn't place are dropped, then panel surfaces whose tab is
    /// gone. Nothing else changes.
    static func loaded(_ session: Session) -> Session {
        let layout = session.effectiveLayout
        var result = session
        let placed = (session.panelTabs ?? []).filter { layout.region(of: .panel($0.id)) != nil }
        result.panelTabs = placed.isEmpty ? nil : placed
        if let stored = session.layout { result.layout = stored.reconciled(from: session, to: result) }
        return result
    }

    /// A panel name is its folder's name: 1-128 characters, no `/`, no control character, not `.` or `..` (which
    /// definitions exist is the runner's, #1417).
    static func validate(name: String) throws {
        let clean = !name.contains("/") && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        guard (1...128).contains(name.count), clean, name != ".", name != ".." else {
            throw ProtocolError(code: .invalidRequest, message: "That isn't a panel name")
        }
    }
}
