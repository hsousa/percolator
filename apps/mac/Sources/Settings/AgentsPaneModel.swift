import Foundation
import PercolatorClient
import PercolatorProtocol

/// Settings > Agents (#457): one row per provider the host lists, in its order: whether it runs and why not, the
/// directories searched for a CLI not found, and its configured binary path (editable for the providers whose path the
/// daemon accepts, `HostSettingKey.binaryPath`). Pure.
struct AgentsPaneModel: Equatable {
    struct Row: Equatable, Identifiable {
        var id: ProviderID
        var name: String
        var available: Bool
        /// "Available · <version>", or why it can't run.
        var status: String
        /// `ProviderAvailability.searchedPathSummary`; nil when nothing was searched.
        var searched: String?
        /// The configured path as written ("" = none: found on PATH).
        var binaryPath: String
        /// The `host.setSetting` key for the path; nil when the daemon has none for this provider.
        var binaryPathKey: String?
        /// The host default new agents start with (#668, the set fields); nil when the daemon has none for this provider.
        var agentDefaults: AgentSettings?
    }

    var rows: [Row]
    /// The host hasn't listed its providers yet.
    var isLoading: Bool { rows.isEmpty }

    init(providers: [ProviderInfo], binaryPaths: [ProviderID: String]?, agentDefaults: [ProviderID: AgentSettings]? = nil) {
        rows = providers.map { info in
            let status: String = if info.available {
                info.version.map { String(localized: "Available · \($0)") } ?? String(localized: "Available")
            } else {
                ProviderAvailability.reasonText(info)
            }
            return Row(
                id: info.id, name: ProviderDisplay.name(for: info), available: info.available, status: status,
                searched: ProviderAvailability.searchedPathSummary(info), binaryPath: binaryPaths?[info.id] ?? "",
                binaryPathKey: HostSettingKey.binaryPathProviders.contains(info.id) ? HostSettingKey.binaryPath(info.id) : nil,
                agentDefaults: HostSettingKey.agentDefaultProviders.contains(info.id) ? agentDefaults?[info.id] ?? AgentSettings() : nil)
        }
    }

    /// What a host default picker's choice sends: nil (Default = the CLI's) removes the key.
    static func value(forDefault choice: String?) -> HostSettingValue {
        choice.map { .string($0) } ?? .unset
    }

    /// What a typed path sends: trimmed; blank removes it.
    static func value(forPath text: String) -> HostSettingValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? .unset : .string(trimmed)
    }
}
