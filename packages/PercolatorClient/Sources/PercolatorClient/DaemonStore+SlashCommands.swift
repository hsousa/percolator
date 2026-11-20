import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// A Welcome's slash commands, details and usage replace all providers' (`adopt`).
    func adoptSlashCommands(_ snapshot: Snapshot) {
        slashCommandsByProvider = snapshot.slashCommands
        slashCommandDetailsByProvider = snapshot.slashCommandDetails
        slashCommandUsageByProvider = snapshot.slashCommandUsage
    }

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

    /// One provider's slash command scores decayed to `now` (nil = Claude; #824): what the composer ranks its popover by.
    public func slashCommandUsage(for id: ProviderID?, at now: Date) -> [String: Double] {
        (slashCommandUsageByProvider[id ?? .claude] ?? [:]).mapValues { $0.score(at: now) }
    }

    /// `slashCommands.used`: the person ran `name` (nil provider = Claude); the new figures arrive on the
    /// `slashCommandUsage` event. A refusal throws its `ProtocolError`, another answer `unexpectedResponse`, no link
    /// `connectionClosed`.
    public func recordSlashCommandUse(_ name: String, provider: ProviderID?) async throws {
        let params = SlashCommandUsedParams(provider: provider ?? .claude, name: name)
        guard case .accepted = try await send(.slashCommandUsed(params)) else { throw ClientError.unexpectedResponse }
    }
}
