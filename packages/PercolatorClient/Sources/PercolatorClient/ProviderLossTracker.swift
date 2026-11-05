import Foundation
import PercolatorProtocol

/// A provider that went unavailable on a host while something depended on it (#235).
public struct ProviderLoss: Equatable, Sendable {
    public var host: HostRef
    /// The host's entry now (`ProviderInfo.unknown` for one it no longer lists).
    public var provider: ProviderInfo
    /// Projects whose `defaultProvider` is it (none when it is Claude: there is nothing to reset to).
    public var projects: [Project]
    /// Live (non-archived) sessions with an agent on it.
    public var sessions: [Session]
    /// False when the host dropped it from its list (`provider` is then `ProviderInfo.unknown`).
    public var isListed: Bool

    public init(host: HostRef, provider: ProviderInfo, projects: [Project], sessions: [Session], isListed: Bool = true) {
        self.host = host
        self.provider = provider
        self.projects = projects
        self.sessions = sessions
        self.isListed = isListed
    }

    /// Its name and why it can't run, worded as the agent banner words it (`ProviderAvailability.block`): an unlisted
    /// provider reads as one the host doesn't offer, never the protocol's "Unknown provider".
    public var block: ProviderBlock { ProviderAvailability.block(provider: provider.id, listed: isListed ? provider : nil) }

    /// The specific reason worth showing (`ProviderAvailability.explanation`); nil when the host gave none.
    public var explanation: String? { ProviderAvailability.explanation(listed: isListed ? provider : nil) }
}

/// Diffs each host's provider list against the last one it saw (#235). Only an available→unavailable transition (or an
/// available provider dropped from the list) is a loss: a host's first list is its baseline (unavailable at launch never
/// fires), an empty list isn't a list (not reported yet), and a flap fires again on each transition. Pure.
public struct ProviderLossTracker: Sendable {
    private var available: [HostRef: Set<ProviderID>] = [:]

    public init() {}

    /// The losses `providers` shows for `host` since its last list, with what depended on each; a loss nothing depends
    /// on is left out. In provider-id order.
    public mutating func update(host: HostRef, providers: [ProviderInfo], projects: [Project], sessions: [Session]) -> [ProviderLoss] {
        guard !providers.isEmpty else { return [] }
        let now = Set(providers.filter(\.available).map(\.id))
        let before = available[host]
        available[host] = now
        guard let before else { return [] }
        return before.subtracting(now).sorted().compactMap { id in
            let listed = providers.first { $0.id == id }
            let affected = id == .claude ? [] : projects.filter { $0.defaultProvider == id }
            let live = sessions.filter { $0.status != .archived && $0.agents.contains { $0.resolvedProvider == id } }
            guard !affected.isEmpty || !live.isEmpty else { return nil }
            return ProviderLoss(host: host, provider: listed ?? .unknown(id), projects: affected, sessions: live, isListed: listed != nil)
        }
    }

    /// Drops `host`'s baseline (the host was removed, its store replaced, or a new connection starts): its next list is a
    /// first one again.
    public mutating func forget(host: HostRef) { available[host] = nil }
}
