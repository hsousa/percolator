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
        case .projectUpdateSetting(let params) where params.key.isMergeQueueCommand:
            let name = await store.project(params.projectID)?.name ?? ""
            return .approvable(summary: "Change the merge queue commands of \(PersonOnly.quoted(name))")
        case .projectUpdateSetting(let params) where params.key.isLandingChoice:
            let name = await store.project(params.projectID)?.name ?? ""
            return .approvable(summary: "Change how work in \(PersonOnly.quoted(name)) lands")
        case .pairingApprove(let id):
            return .approvable(summary: PersonOnly.pairingSummary(id: id, pending: await remote?.pairing.pending))
        case .agentSetSettings(let params):
            return await agentModeLoosen(params.agentID) { agent in
                agent.settings = params.settings.isEmpty ? nil : params.settings
                return true
            }
        case .agentSetProvider(let params):
            // #530: the switch drops the agent's own settings (`setAgentProvider`); the same provider is a no-op.
            return await agentModeLoosen(params.agentID) { agent in
                guard agent.resolvedProvider != params.provider else { return false }
                agent.provider = params.provider
                agent.settings = nil
                return true
            }
        case .sessionCreate(let params):
            return await createModeLoosen(params.settings, provider: params.provider, in: params.projectID) { "Create a session in \($0)" }
        case .agentCreate(let params):
            guard let session = await store.session(params.sessionID) else { return nil }
            return await createModeLoosen(params.settings, provider: params.provider, in: session.projectID) { _ in
                "Add an agent to \(PersonOnly.quoted(session.name, or: "a session"))"
            }
        case .remoteConfigure(let params):
            guard let remote else { return nil }
            let old = remote.current
            guard let new = try? RemoteConfigValidator.resolve(params, over: old, defaultNetworks: remote.defaultNetworks()),
                  PersonOnly.loosens(remote: old, to: new) else { return nil }
            return .approvable(summary: PersonOnly.remoteSummary(old: old, new: new))
        default:
            return PersonOnly.candidate(request)
        }
    }

    /// #866: a create's own settings (`SessionCreateParams.settings`, `AgentCreateParams.settings`) judged like a pick on the agent it would make: its
    /// resolved mode with them against without them (the provider the create would run, the project's layers). No mode
    /// in them, or an unknown project (the handler refuses), is open.
    /// `summary`: what is made, given the project's quoted name.
    private func createModeLoosen(
        _ settings: AgentSettings?, provider requested: ProviderID?, in projectID: ProjectID, summary: (String) -> String
    ) async -> PersonOnly? {
        guard let settings, settings.permissionMode != nil,
              let project = await store.project(projectID) else { return nil }
        let fallback = await manager.usableDefaultProvider(of: project)
        let provider = requested ?? fallback ?? .claude
        let bare = Agent(id: AgentID(host: hostID), conversationID: nil, previousConversationIDs: [], provider: provider)
        var picked = bare
        picked.settings = settings
        let config = await manager.configs.config(for: project)
        let before = await agents.resolvedSettings(for: bare, config: config).permissionMode
        let after = await agents.resolvedSettings(for: picked, config: config).permissionMode
        guard PersonOnly.loosens(from: before, to: after) else { return nil }
        let mode = PersonOnly.modeName(after).map { " with the permission mode \($0)" } ?? ""
        return .approvable(summary: summary(PersonOnly.quoted(project.name, or: "a project")) + mode)
    }

    /// The agent's effective permission mode after `change` against before it (project and global layers included:
    /// clearing an override can loosen too). `change` returns false for a request that changes nothing.
    private func agentModeLoosen(_ agentID: AgentID, _ change: (inout Agent) -> Bool) async -> PersonOnly? {
        guard let session = await store.session(containingAgent: agentID),
              let agent = session.agents.first(where: { $0.id == agentID }),
              let project = await store.project(session.projectID) else { return nil }
        var changed = agent
        guard change(&changed) else { return nil }
        let config = await manager.configs.config(for: project)
        let before = await agents.resolvedSettings(for: agent, config: config).permissionMode
        let after = await agents.resolvedSettings(for: changed, config: config).permissionMode
        guard PersonOnly.loosens(from: before, to: after) else { return nil }
        let mode = PersonOnly.modeName(after).map { " to \($0)" } ?? ""
        return .approvable(summary: "Change the permission mode of an agent in \(PersonOnly.quoted(session.name, or: "a session"))\(mode)")
    }
}
