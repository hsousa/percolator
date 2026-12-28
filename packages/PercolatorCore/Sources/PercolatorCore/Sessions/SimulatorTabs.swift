import Foundation
import PercolatorProtocol

/// A session's simulator tabs (#290): what `simulator.openTab` and `simulator.setTabDevice` do, and which tabs a layout
/// `closeTab` removes. Pure: `StateStore` persists the result and publishes it once.
enum SimulatorTabs {
    static let maxTabs = 8

    /// Shape check only (the udid is never run here): a canonical UUID, else `invalidRequest`.
    static func validate(udid: String) throws {
        _ = try canonical(udid)
    }

    /// The udid in `UUID.uuidString` (uppercase) form: what is stored and compared, so two spellings of one device share a tab.
    static func canonical(_ udid: String) throws -> String {
        guard let parsed = UUID(uuidString: udid) else { throw ProtocolError(code: .invalidRequest, message: "Not a simulator id") }
        return parsed.uuidString
    }

    /// `udid` set and a tab already on it → that tab (placed at the end of the `openingRegion` for `named` if the layout lacks it); else a new
    /// tab `newID` (≤ `maxTabs`). The tab's region is un-collapsed.
    static func open(
        udid: String?, region named: LayoutRegion?, in session: Session, newID: SimulatorTabID, openedBy agent: AgentID? = nil
    ) throws -> (session: Session, tab: SimulatorTabID) {
        let udid = try udid.map(canonical)
        var result = session
        var tabs = session.simulatorTabs ?? []
        let id: SimulatorTabID
        if let udid, let existing = tabs.first(where: { $0.udid == udid }) {
            id = existing.id
        } else {
            guard tabs.count < maxTabs else {
                throw ProtocolError(code: .invalidRequest, message: "A session holds at most \(maxTabs) simulator tabs")
            }
            id = newID
            tabs.append(SimulatorTab(id: newID, udid: udid, openedBy: agent))
            result.simulatorTabs = tabs
        }
        let surface = Surface.simulator(id)
        var layout = session.effectiveLayout
        let target: LayoutRegion
        if let placed = layout.region(of: surface) {
            target = placed
        } else {
            // #666: siblings, else `named`, else side (`SessionLayout.openingRegion`).
            target = layout.openingRegion(for: surface, named: named)
            layout = try LayoutEngine.apply(.openTab(surface, in: target, at: nil), to: layout, in: result)
        }
        if layout.isCollapsed(target) {
            layout = try LayoutEngine.apply(.setCollapsed(target, false), to: layout, in: result)
        }
        if layout != session.effectiveLayout { result.layout = layout }
        return (result, id)
    }

    /// Unknown tab `notFound`; the same udid leaves the session unchanged.
    static func setDevice(_ params: SimulatorTabDeviceParams, in session: Session) throws -> Session {
        let udid = try canonical(params.udid)
        guard var tabs = session.simulatorTabs, let index = tabs.firstIndex(where: { $0.id == params.tabID }) else {
            throw ProtocolError(code: .notFound, message: "No such simulator tab \(params.tabID)")
        }
        guard tabs[index].udid != udid else { return session }
        tabs[index].udid = udid
        var result = session
        result.simulatorTabs = tabs
        return result
    }

    /// `invalidRequest` when `ops` would close a tab with unsent notes (#1648), as `BrowserTabs.refuseClosingNotes`.
    static func refuseClosingNotes(by ops: [LayoutOp], from session: Session, layout: SessionLayout) throws {
        let kept = Set((removingClosed(by: ops, from: session, layout: layout) ?? []).map(\.id))
        guard let tab = session.simulatorTabs?.first(where: { $0.noteCount != nil && !kept.contains($0.id) }) else { return }
        let count = tab.noteCount ?? 0
        throw ProtocolError(
            code: .invalidRequest,
            message: "Simulator tab \(tab.id) holds \(count) note\(count == 1 ? "" : "s") the person hasn't sent: only they can close it. Leave it open.")
    }

    /// The tabs left after `ops`: one a `closeTab` closed is removed unless the batch's resulting `layout` shows it
    /// again. Nil when none is left.
    static func removingClosed(by ops: [LayoutOp], from session: Session, layout: SessionLayout) -> [SimulatorTab]? {
        let closed = Set(ops.compactMap { op -> SimulatorTabID? in
            if case .closeTab(.simulator(let id)) = op { return id }
            return nil
        })
        guard !closed.isEmpty, let tabs = session.simulatorTabs else { return session.simulatorTabs }
        let kept = tabs.filter { !closed.contains($0.id) || layout.region(of: .simulator($0.id)) != nil }
        return kept.isEmpty ? nil : kept
    }
}
