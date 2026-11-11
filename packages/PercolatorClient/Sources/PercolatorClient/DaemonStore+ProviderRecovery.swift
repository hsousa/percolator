import Foundation
import PercolatorProtocol

/// An unavailable provider's recovery (#457): Check Again and switching an agent's provider.
extension DaemonStore {
    /// `providers.check`: the daemon captures the login shell now and re-probes; the answer replaces `providers` (the
    /// same list the `providers` event carries, which comes only when it changed).
    @discardableResult
    public func checkProviders() async throws -> [ProviderInfo] {
        guard case .providers(let infos) = try await send(.providersCheck) else { throw ClientError.unexpectedResponse }
        providers = infos
        return infos
    }

    /// `agent.setProvider`: moves an agent without a conversation (or, with `clearConversation`, a project home's agent
    /// after the person confirmed) to `provider`. The answer is upserted like `clearAgent`'s; the session's new account pin
    /// arrives with `session.upserted`. A refusal (`conversationStarted`, `providerUnavailable`, …) throws.
    @discardableResult
    public func setAgentProvider(_ agentID: AgentID, to provider: ProviderID, clearConversation: Bool = false) async throws -> Agent {
        let params = AgentSetProviderParams(agentID: agentID, provider: provider, clearConversation: clearConversation)
        guard case .agent(let agent) = try await send(.agentSetProvider(params)) else { throw ClientError.unexpectedResponse }
        replace(agent)
        return agent
    }
}
