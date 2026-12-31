import Foundation
import PercolatorProtocol

extension StateStore {
    /// `panel.setColumns` (#1567): stores the person's columns of a table; nothing is published when nothing changed. Refusals as
    /// `setPanelState`'s.
    public func setPanelColumns(_ params: PanelSetColumnsParams) throws {
        guard let current = session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        let tabs = try PanelTabs.setColumns(params.columns, of: params.table, in: params.tabID, in: current).panelTabs
        try updateSession(current.id) { $0.panelTabs = tabs }
    }
}
