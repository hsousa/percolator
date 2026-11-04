import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// The host's Claude slash commands (empty until known) (#197).
    public var slashCommands: [String] { slashCommandsByProvider[.claude] ?? [] }

    /// The host's slash commands for a provider (nil = Claude); empty until that provider's list arrives.
    public func slashCommands(for id: ProviderID?) -> [String] { slashCommandsByProvider[id ?? .claude] ?? [] }

    /// Details of one provider's slash commands by name (nil = Claude); empty until known. First of a duplicate name wins.
    public func slashCommandDetails(for id: ProviderID?) -> [String: SlashCommandDetail] {
        Dictionary(
            (slashCommandDetailsByProvider[id ?? .claude] ?? []).map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first })
    }
}
