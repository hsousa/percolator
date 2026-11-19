import Foundation
import PercolatorProtocol

extension AgentSupervisor {
    /// Every registered provider's CLI settings files (`AgentProvider.cliDefaultsFiles`, #668) in the agent environment
    /// known now (never waiting on a login-shell capture) under the global config: an edit re-probes the CLI defaults.
    func cliDefaultsFiles() async -> [URL] {
        await cliDefaultsInputs().flatMap { provider, environment in provider.cliDefaultsFiles(environment: environment) }
    }

    /// Each registered provider with its agent environment (no account overlay) under the global config.
    private func cliDefaultsInputs() async -> [(any AgentProvider, [String: String])] {
        let (providers, base, config) = await cliDefaultsContext()
        return providers.map { ($0, $0.launchEnvironment(base: base, config: config, accountOverlay: [:])) }
    }
}
