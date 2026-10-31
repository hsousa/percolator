import Foundation
import PercolatorProtocol

/// What a provider's pickers offer (models, efforts, permission modes and their labels), decided once for the status bar
/// and the Settings project-default pickers. Claude, and Claude's entry while it is unavailable (not yet reported), keep
/// the built-in lists; any other provider offers exactly what its `ProviderInfo` reports.
public struct ProviderChoices: Equatable, Sendable {
    /// The provider is Claude (or unknown yet, which behaves as Claude).
    public let isClaude: Bool
    /// The modes a mode menu offers: Claude's `claudeModes` (no `dontAsk`), else the provider's own values.
    public let modes: [String]
    /// The modes a settings default may name: Claude's whole `AgentSettings.permissionModes` (`dontAsk` included, as
    /// before), else the provider's own values.
    public let defaultModes: [String]
    public let efforts: [String]
    public let usageWindows: Bool
    private let modeLabels: [String: String]

    public init(provider: ProviderInfo?) {
        let isClaude = provider == nil || provider?.id == .claude
        let builtIn = provider == nil || (isClaude && provider?.available == false)
        self.isClaude = isClaude
        let own = provider?.permissionModes ?? []
        if isClaude {
            modes = StatusBarModel.claudeModes
            defaultModes = builtIn || own.isEmpty ? AgentSettings.permissionModes : own.map { Self.normalized($0.value) }
            modeLabels = [:]
        } else {
            modes = own.map(\.value)
            defaultModes = modes
            modeLabels = Dictionary(own.map { ($0.value, $0.label) }, uniquingKeysWith: { first, _ in first })
        }
        efforts = builtIn ? AgentSettings.effortLevels : (provider?.effortLevels ?? [])
        usageWindows = builtIn || (provider?.usageWindows ?? true)
    }

    /// The mode's label: Claude's wording (its `default` is `manual`), else the provider's own, else the raw value.
    public func label(forMode mode: String) -> String {
        isClaude ? StatusBarModel.modeLabel(mode) : (modeLabels[mode] ?? mode)
    }

    /// The pick as stored: Claude's `default` is `manual`.
    public func normalized(mode: String) -> String { isClaude ? Self.normalized(mode) : mode }

    /// The catalog, else Claude's built-in aliases (other providers have none).
    public func models(catalog: [ModelInfo]) -> [ModelInfo] {
        catalog.isEmpty ? (isClaude ? StatusBarModel.builtInModels : []) : catalog
    }

    private static func normalized(_ mode: String) -> String { mode == "default" ? "manual" : mode }
}
