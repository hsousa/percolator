import Foundation
import PercolatorProtocol

extension ProviderInfo {
    /// What Claude supports, used while Claude's own entry isn't known yet (a host that hasn't reported its providers
    /// or reports Claude unavailable): the app keeps every Claude feature, as before providers existed.
    public static let claudeBuiltIn = ProviderInfo(
        id: .claude, displayName: "Claude", available: true,
        terminalHandoff: true, liveSettings: true, backgroundTasks: true, slashCommands: true, askQuestion: true,
        cost: true, loginNeedsCode: true, usageWindows: true, usageURL: URL(string: "https://claude.ai/settings/usage"),
        icon: "claude", fork: true
    )

    /// The one rule for what a provider supports on screen: nil, or Claude's entry while it is unreported or
    /// unavailable, is `claudeBuiltIn`; any other entry is what the host reported, except that a Claude entry without
    /// a `usageURL` or `icon` (a protocol-39 daemon from before the field) gets the built-in one. Every capability gate (tasks,
    /// cost, usage link, hand-off, slash commands) reads this, so no two places can disagree.
    public static func effective(_ info: ProviderInfo?) -> ProviderInfo {
        guard let info else { return .claudeBuiltIn }
        guard info.id == .claude else { return info }
        guard info.available else { return .claudeBuiltIn }
        guard info.usageURL == nil || info.icon == nil else { return info }
        var filled = info
        if filled.usageURL == nil { filled.usageURL = claudeBuiltIn.usageURL }
        if filled.icon == nil { filled.icon = claudeBuiltIn.icon }
        return filled
    }

    /// Whether a turn's cost is shown for a provider (`effective(info).cost`).
    public static func showsCost(_ info: ProviderInfo?) -> Bool { effective(info).cost }
}

/// Whether the Background Tasks tab, chip and links exist for a provider.
public enum TasksGating {
    public static func isEnabled(provider: ProviderInfo?) -> Bool { ProviderInfo.effective(provider).backgroundTasks }

    /// `value` while the provider supports background tasks, else nil: the chip, its open action and the transcript's
    /// task links all go through it.
    public static func gated<T>(_ value: T?, provider: ProviderInfo?) -> T? { isEnabled(provider: provider) ? value : nil }

    /// What a Tasks tab shows for its agent's provider.
    public enum TabContent: Equatable, Sendable {
        case list
        /// The provider has no background tasks (a tab restored from before, say): said in place of the list.
        case unavailable(providerName: String)
    }

    public static func tabContent(provider: ProviderInfo?) -> TabContent {
        isEnabled(provider: provider) ? .list : .unavailable(providerName: ProviderDisplay.name(for: provider))
    }
}

/// Provider names for the strings that used to say "Claude". Pure.
public enum ProviderDisplay {
    /// Said when a provider's folder can't be named safely.
    public static let genericHome = "its own folder"

    /// Claude's name, the default of views that take a provider name.
    public static let claudeName = "Claude"

    /// The longest provider name shown (a host-supplied name is cut to it).
    public static let maxNameLength = 40

    /// The provider an account badge names: the pinned account's provider, else (no account, or one the host doesn't
    /// list) the session's first agent's, else Claude.
    public static func badgeProvider(accountID: AccountID?, accounts: [Account], agents: [Agent]) -> ProviderID {
        if let accountID, let account = accounts.first(where: { $0.id == accountID }) { return ProviderID(account.provider) }
        return agents.first?.resolvedProvider ?? .claude
    }

    /// The provider's display name (Claude's built-in "Claude" while its entry is unreported), host-supplied so cleaned
    /// like a device name (controls and bidi marks stripped, trimmed, cut to `maxNameLength`); the id when nothing is left.
    public static func name(for info: ProviderInfo?) -> String {
        let info = ProviderInfo.effective(info)
        let cleaned = DeviceName.cleaned(info.displayName)
        let name = String(cleaned.prefix(maxNameLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? info.id.rawValue : name
    }

    /// Where the provider's CLI keeps its own settings: `~/.<id>` (`~/.claude`, `~/.codex`). An id that isn't a plain
    /// directory-name token (ASCII letters, digits, `-`, `_`; at most 64) is never put in a path: `genericHome`.
    public static func home(for id: ProviderID) -> String {
        let token = id.rawValue
        let safe = !token.isEmpty && token.utf8.count <= 64
            && token.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D || $0 == 0x5F }
        return safe ? "~/.\(token)" : genericHome
    }

    /// The one provider all of `providers` (accounts' `provider` strings) belong to: Claude for none; nil when mixed.
    public static func sole(of providers: [String]) -> ProviderID? {
        let ids = Set(providers.map { ProviderID($0) })
        return ids.isEmpty ? .claude : (ids.count == 1 ? ids.first : nil)
    }

    /// The provider of the agent `id` among `sessions` (an agent without a stored provider is Claude's); nil when no
    /// session holds the agent.
    public static func provider(ofAgent id: AgentID, in sessions: some Sequence<Session>) -> ProviderID? {
        for session in sessions {
            if let agent = session.agents.first(where: { $0.id == id }) { return agent.resolvedProvider }
        }
        return nil
    }
}
