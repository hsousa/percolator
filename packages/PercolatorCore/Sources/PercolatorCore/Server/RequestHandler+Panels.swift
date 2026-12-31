import Foundation
import PercolatorProtocol

extension RequestHandler {
    static let readOnlyAgentCallback =
        "This agent's permission mode only reads, so it can't run a panel's callback code: check open, state or choices events, or ask the person"

    /// Why a tool's `panel.check` is refused, judged after `allows`; nil for any other request. A callback event runs the
    /// program's own write code (a button's), so an agent whose mode only reads may check `open`, `state` and `choices` events only.
    func toolPanelCheckRefusal(_ request: Request, scope: ToolScope) async -> ProtocolError? {
        guard case .panelCheck(let params) = request, let kind = params.event?["kind"]?.stringValue,
              kind != "open", kind != "state", kind != PanelService.choicesEvent, await agentOnlyReads(scope) else { return nil }
        return ProtocolError(code: .permissionDenied, message: Self.readOnlyAgentCallback)
    }

    /// Panel tabs (#1416, ADR 0050). `panel.list` and `panel.check` (#1426) are the agent tools': a check runs the program
    /// once without a tab and never a verb. `panel.act`, `panel.trust`, `panel.refresh`, `panel.image`, `panel.setImageHost` (#1663) and `panel.setColumns` (#1567) are person only: tools are denied by `allows`'s default,
    /// and must stay so (a program's output or a prompt injection must never reach a verb or approve a panel). The runner
    /// (#1417, `PanelService`) runs a tab on its first view and on each state change; a click (`panel.act`, #1424) runs what
    /// the tab's tree carries through `PanelService.act` and `performPanelVerb`.
    /// `panel.render.answer` (#1427, ADR 0052) is a Mac app's picture for the `panel.render` sent to `connection` alone:
    /// tools are denied by `allows`'s default, and the token binds the answer to the asked connection.
    func handlePanel(_ request: Request, connection: UUID?) async throws -> Response {
        switch request {
        case .panelOpen(let params):
            try await panels?.requireDefinition(named: params.panel, in: params.sessionID)
            let tab = try await manager.openPanelTab(params)
            if let panels { _ = try await panels.view(of: PanelTabTarget(sessionID: params.sessionID, tabID: tab.id)) }
            return .panelTab(tab)
        case .panelSetState(let params):
            let before = try await store.panelTab(params.tabID, in: params.sessionID)
            let after = try await manager.setPanelState(params)
            if after != before { await panels?.rerun(PanelTabTarget(sessionID: params.sessionID, tabID: params.tabID), trigger: .state) }
            return .accepted
        case .panelSetColumns(let params):
            // Never a rerun: the program doesn't know the person's columns.
            try await store.setPanelColumns(params)
            return .accepted
        case .panelView(let target):
            guard let panels else {
                _ = try await store.panelTab(target.tabID, in: target.sessionID)
                return .panelView(PanelView(sessionID: target.sessionID, tabID: target.tabID))
            }
            return .panelView(try await panels.view(of: target))
        case .panelTrust(let params):
            guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
            try await panels.trust(params)
            return .accepted
        case .panelRefresh(let target):
            _ = try await store.panelTab(target.tabID, in: target.sessionID)
            await panels?.rerun(target, trigger: .reload)
            return .accepted
        case .panelAct(let params):
            guard let panels else {
                _ = try await store.panelTab(params.tabID, in: params.sessionID)
                return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels"))
            }
            let handler = self
            return .panelActed(try await panels.act(params) { command, target in try await handler.performPanelVerb(command, in: target) })
        case .panelList(let params):
            guard let panels else {
                guard await store.session(params.sessionID) != nil else {
                    return .failure(ProtocolError(code: .notFound, message: "No such session \(params.sessionID)"))
                }
                return .panels([])
            }
            return .panels(try await panels.list(params.sessionID))
        case .panelCatalog(let params):
            // A bare handler (tests) lists nothing, like `panel.list`.
            guard let panels else { return .panels([]) }
            return .panels(try await panels.catalog(params.projectID))
        case .panelCustomize, .panelCompare, .panelKeepCustomized, .panelResetToBundled:
            return try await handlePanelCustomize(request)
        case .panelCheck(let params):
            guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
            return .panelChecked(try await panels.check(params))
        case .panelChoices(let params):
            guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
            return .panelChoices(try await panels.choices(params))
        case .panelImage(let params):
            guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
            return .panelImage(try await panels.image(params))
        case .panelSetImageHost(let params):
            guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
            try await panels.setImageHost(params)
            return .accepted
        case .panelRenderAnswer(let params):
            guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
            guard let connection else { return .failure(ProtocolError(code: .invalidRequest, message: "No picture was asked of this caller")) }
            try await panels.renderers.answer(params, from: connection)
            return .accepted
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a panel request"))
        }
    }

    /// Customize and what follows from it (#1430): person only, tools are denied by `allows`'s default.
    private func handlePanelCustomize(_ request: Request) async throws -> Response {
        guard let panels else { return .failure(ProtocolError(code: .unsupported, message: "This host's Percolator can't run panels")) }
        switch request {
        case .panelCustomize(let params): return .panels([try await panels.customize(params.panel)])
        case .panelCompare(let params): return .panelComparison(try await panels.compare(params.panel))
        case .panelKeepCustomized(let params): try await panels.keepCustomized(params)
        case .panelResetToBundled(let params): try await panels.resetToBundled(params.panel)
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't about a bundled panel"))
        }
        return .accepted
    }

    /// `session.archive`; the panel runs of the sessions it archived (children too) stop (#1417).
    func archiveSession(_ params: SessionArchiveParams, byTool: Bool) async throws -> Session {
        let archived = try await manager.archiveSession(params, byTool: byTool)
        await panels?.forgetEnded()
        return archived
    }

    /// `layout.apply`; a panel tab it closed stops its run and drops its view (#1417).
    func applyLayout(_ params: LayoutApplyParams, byAgent: Bool) async throws -> Session {
        let session = try await manager.applyLayout(params, byAgent: byAgent)
        guard let panels else { return session }
        let kept = Set((session.panelTabs ?? []).map(\.id))
        let closed = params.ops.compactMap { op -> PanelTabID? in
            if case .closeTab(.panel(let id)) = op, !kept.contains(id) { return id }
            return nil
        }
        if !closed.isEmpty { await panels.forget(closed) }
        return session
    }
}
