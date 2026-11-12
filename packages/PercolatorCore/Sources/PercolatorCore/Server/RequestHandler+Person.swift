import Foundation
import PercolatorProtocol

extension RequestHandler {
    /// `PersonOnly.candidate` narrowed to the loosening direction from current state (ADR 0005, #490). Judged when the
    /// request arrives; a request the handler will refuse anyway (unknown agent or project, invalid remote params) is open.
    public func personOnly(_ request: Request) async -> PersonOnly? {
        switch request {
        case .projectSetTrust(let params):
            guard params.hash != nil else { return nil }
            let name = await store.project(params.projectID)?.name ?? ""
            return .approvable(summary: "Trust the commands \(PersonOnly.quoted(name)) commits")
        case .projectUpdateSetting(let params) where params.key == .permissionMode:
            let name = await store.project(params.projectID)?.name ?? ""
            return .approvable(summary: "Change the default permission mode of \(PersonOnly.quoted(name))")
        case .pairingApprove(let id):
            return .approvable(summary: PersonOnly.pairingSummary(id: id, pending: await remote?.pairing.pending))
        case .agentSetSettings(let params):
            return await agentSettingsLoosen(params)
        case .remoteConfigure(let params):
            guard let remote else { return nil }
            let old = remote.current
            guard let new = try? RemoteConfigValidator.resolve(params, over: old), PersonOnly.loosens(remote: old, to: new) else { return nil }
            return .approvable(summary: PersonOnly.remoteSummary(old: old, new: new))
        default:
            return PersonOnly.candidate(request)
        }
    }

    /// The agent's effective permission mode after the change against before it (project and global layers included:
    /// clearing an override can loosen too).
    private func agentSettingsLoosen(_ params: SetAgentSettingsParams) async -> PersonOnly? {
        guard let session = await store.session(containingAgent: params.agentID),
              let agent = session.agents.first(where: { $0.id == params.agentID }),
              let project = await store.project(session.projectID) else { return nil }
        let config = await manager.configs.config(for: project)
        let before = await agents.resolvedSettings(for: agent, config: config).permissionMode
        var changed = agent
        changed.settings = params.settings.isEmpty ? nil : params.settings
        let after = await agents.resolvedSettings(for: changed, config: config).permissionMode
        guard PersonOnly.loosens(from: before, to: after) else { return nil }
        let mode = PersonOnly.modeName(after).map { " to \($0)" } ?? ""
        return .approvable(summary: "Change the permission mode of an agent in \(PersonOnly.quoted(session.name, or: "a session"))\(mode)")
    }
}
