import Foundation
import PercolatorProtocol

/// Rules over a host's raw provider list (`DaemonStore.providers`), never `ProviderInfo.effective` (which keeps an
/// unavailable Claude's features on screen) (#235): which provider a project's new sessions get
/// (`effectiveProvider`) and why an agent's provider can't take prompts (`composerBlock`). Pure.
public enum ProviderAvailability {
    /// The provider a project's new sessions get when the request names none, as the daemon's
    /// `SessionManager.usableDefaultProvider` decides it: the project's default while the host lists it available,
    /// else Claude. A nil project (not known here) is Claude.
    public static func effectiveProvider(of project: Project?, in providers: [ProviderInfo]) -> ProviderID {
        guard let id = project?.defaultProvider, providers.first(where: { $0.id == id })?.available == true else { return .claude }
        return id
    }

    /// Why an agent on `provider` can't take prompts here: the host doesn't list it (unregistered, removed, or
    /// `Agent.unreadableProvider`), or lists it unavailable. Nil while it can run, and while `providers` is empty (not
    /// reported yet, or an older daemon): the composer never flashes blocked during a connect.
    public static func composerBlock(provider: ProviderID, providers: [ProviderInfo]) -> ProviderBlock? {
        guard !providers.isEmpty else { return nil }
        let info = providers.first { $0.id == provider }
        if info?.available == true { return nil }
        return block(provider: provider, listed: info)
    }

    /// How `provider` reads when it can't run: `listed` is the host's entry for it, nil when the host doesn't list it.
    /// The one wording for the banner (`composerBlock`) and the loss alert (`ProviderLoss.block`).
    public static func block(provider: ProviderID, listed info: ProviderInfo?) -> ProviderBlock {
        // An unreadable provider's id ("unknown") isn't a name.
        let name = if let info { ProviderDisplay.name(for: info) } else if provider == Agent.unreadableProvider {
            String(localized: "This agent's provider")
        } else {
            provider.rawValue
        }
        return ProviderBlock(
            provider: provider, name: name,
            reason: explanation(listed: info) ?? String(localized: "It can't run on this host right now."))
    }

    /// Why a provider can't run, when there is something specific to say: the host doesn't offer it (unlisted, `info`
    /// nil), or the host's own reason (`reason(of:)`). Nil for a listed provider with no reason.
    public static func explanation(listed info: ProviderInfo?) -> String? {
        guard let info else { return String(localized: "This host doesn't offer it.") }
        return reason(of: info)
    }

    /// The host's `unavailableReason`, trimmed; nil when absent or blank.
    public static func reason(of info: ProviderInfo) -> String? {
        let trimmed = info.unavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// An agent's provider can't run on its host (#235): the banner names it and says why; the composer is disabled.
public struct ProviderBlock: Equatable, Sendable {
    public var provider: ProviderID
    /// The provider's display name (`ProviderDisplay.name`; the raw id for one the host doesn't list, "This agent's
    /// provider" for `Agent.unreadableProvider`).
    public var name: String
    /// The host's `unavailableReason` (trimmed, blank = none), else a generic sentence; "This host doesn't offer it." for
    /// an unlisted provider.
    public var reason: String

    public init(provider: ProviderID, name: String, reason: String) {
        self.provider = provider
        self.name = name
        self.reason = reason
    }
}
