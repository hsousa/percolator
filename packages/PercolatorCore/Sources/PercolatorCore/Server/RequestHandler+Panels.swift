import Foundation
import PercolatorProtocol

extension RequestHandler {
    /// Panel tabs (#1416, ADR 0050). `panel.act` is person only: tools are denied by `allows`'s default, and must stay so
    /// (a program's output or a prompt injection must never reach a verb). Nothing runs panels before the runner (#1417),
    /// so a view has no tree yet and an act is `unsupported`; verbs and callbacks arrive with #1424.
    func handlePanel(_ request: Request) async throws -> Response {
        switch request {
        case .panelOpen(let params):
            return .panelTab(try await manager.openPanelTab(params))
        case .panelSetState(let params):
            try await manager.setPanelState(params)
            return .accepted
        case .panelView(let target):
            _ = try await store.panelTab(target.tabID, in: target.sessionID)
            return .panelView(PanelView(sessionID: target.sessionID, tabID: target.tabID))
        case .panelAct(let params):
            _ = try await store.panelTab(params.tabID, in: params.sessionID)
            return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels yet"))
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a panel request"))
        }
    }
}
