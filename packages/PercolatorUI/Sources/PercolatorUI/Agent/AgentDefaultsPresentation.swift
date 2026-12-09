import Foundation
import PercolatorClient
import PercolatorProtocol

/// Host-wide agent defaults (#668) as clients show them: the per-provider pickers of Settings > Agents, the CLI default
/// their Default entry stands for, and where a project's Default comes from. Rank (the daemon's `AgentSettings.resolved`):
/// agent pick > project > global `agent.*` (legacy) > host provider default > CLI default.
public enum AgentDefaultsPresentation {
    public typealias Field = HostSettingKey.AgentDefaultField

    /// Where an inherited value comes from.
    public enum Source: Equatable, Sendable {
        /// The global config's provider-neutral `agent.*`.
        case globalConfig
        /// The host's default for the provider (`<provider>.model|effort|permissionMode`).
        case host
        /// The provider's CLI on its own.
        case cli
    }

    /// What `provider`'s CLI starts on without a flag: what the daemon's probe read it applies (Claude's `get_settings`),
    /// its model else the catalog's default (Claude's `default` entry's resolved model; another provider lists its
    /// default first); nothing known = empty.
    public static func cliDefault(_ provider: ProviderID, hostSettings: HostSettings?, catalog: [ModelInfo]) -> AgentSettings {
        var known = hostSettings?.cliDefaults?[provider] ?? AgentSettings()
        if known.model == nil {
            known.model = if provider == .claude {
                catalog.first { $0.value == StatusBarModel.defaultModelValue }?.resolvedModel
            } else {
                catalog.first?.value
            }
        }
        return known
    }

    /// The note under a model the provider's (known, non-empty) catalog doesn't list, by alias or resolved id: a retired
    /// model keeps failing launches until the default changes (#814 detects it at launch).
    public static func notOfferedNote(_ model: String?, catalog: [ModelInfo], providerName: String) -> String? {
        guard let model, !catalog.isEmpty, !catalog.contains(where: { $0.value == model || $0.resolvedModel == model }) else { return nil }
        return String(localized: "Not offered by \(providerName) on this host", bundle: #bundle)
    }

    /// The note under a default whose model `provider` refused as not found since the daemon started (#814,
    /// `HostSettings.unavailableModels`); it outranks `notOfferedNote`. Nil when the model ran or nobody tried it.
    public static func refusedNote(_ model: String?, provider: ProviderID, hostSettings: HostSettings?, providerName: String) -> String? {
        guard let model, hostSettings?.unavailableModels?[provider]?.contains(model) == true else { return nil }
        return String(localized: "\(providerName) refused this model: agents using it can't run a turn", bundle: #bundle)
    }

    /// The info a host default is checked against, as the daemon checks it: Claude's built-in lists (nil) while Claude is
    /// unreported or unavailable, else the reported entry.
    static func checkingInfo(_ info: ProviderInfo?) -> ProviderInfo? {
        guard let info else { return nil }
        return info.id == .claude && !info.available ? nil : info
    }

    /// The fields of a written host default that apply (the daemon's `hostDefault`): what the provider accepts.
    public static func applying(_ written: AgentSettings, providerInfo: ProviderInfo?) -> AgentSettings {
        written.keepingValid(for: checkingInfo(providerInfo))
    }

    /// The warning under a host default mode that runs unattended: it reaches every new agent.
    public static func unattendedNote(_ mode: String?, providerInfo: ProviderInfo?) -> String? {
        guard let mode, AgentSettings.isDangerous(mode: mode, for: checkingInfo(providerInfo)) else { return nil }
        return String(localized: "New agents run commands without asking you first", bundle: #bundle)
    }

    /// The note under a written host default field that doesn't apply (hand-edited, or the provider's lists changed).
    public static func notAppliedNote(_ field: Field, _ written: AgentSettings, providerInfo: ProviderInfo?) -> String? {
        guard written[field] != nil, applying(written, providerInfo: providerInfo)[field] == nil else { return nil }
        return String(localized: "\(ProviderDisplay.name(for: providerInfo)) doesn't take this value, so new agents don't use it", bundle: #bundle)
    }

    /// The model Percolator passes for a project: its own pick, else an inherited global or host default; nil when only
    /// the CLI's own default applies (nothing of Percolator's to check against the catalog).
    public static func passedModel(
        pick: String?, provider: ProviderID, providerInfo: ProviderInfo?, hostSettings: HostSettings?, catalog: [ModelInfo]
    ) -> String? {
        if let pick { return pick }
        guard let (value, source) = inherited(.model, provider: provider, providerInfo: providerInfo, hostSettings: hostSettings, catalog: catalog),
              source != .cli else { return nil }
        return value
    }

    /// Settings > Agents' note when the global config's `agent.*` is set: those keys outrank every host default.
    public static func legacyNote(_ legacy: AgentSettings?) -> String? {
        guard let legacy, !legacy.isEmpty else { return nil }
        let keys = [(legacy.model, "agent.model"), (legacy.effort, "agent.effort"), (legacy.permissionMode, "agent.permissionMode")]
            .compactMap { $0.0 == nil ? nil : $0.1 }
        let list = keys.count == 1 ? keys[0] : keys.dropLast().joined(separator: ", ") + " and " + (keys.last ?? "")
        return String(localized: "config.json also sets \(list) for every provider; those win over the defaults here.", bundle: #bundle)
    }

    /// The value a project's Default stands for and its source: the legacy global value the provider accepts, else the
    /// host default (already the applying ones), else the CLI default; nil when none is known.
    public static func inherited(
        _ field: Field, provider: ProviderID, providerInfo: ProviderInfo?, hostSettings: HostSettings?, catalog: [ModelInfo]
    ) -> (value: String, source: Source)? {
        let legacy = (hostSettings?.legacyAgentDefaults ?? AgentSettings()).keepingValid(for: providerInfo)
        if let value = legacy[field] { return (value, .globalConfig) }
        let host = applying(hostSettings?.agentDefaults?[provider] ?? AgentSettings(), providerInfo: providerInfo)
        if let value = host[field] { return (value, .host) }
        if let value = cliDefault(provider, hostSettings: hostSettings, catalog: catalog)[field] { return (value, .cli) }
        return nil
    }

    /// What a new session in a project with `project`'s settings starts with, per field (#1072).
    public static func newSession(
        project: ProjectSettings?, provider: ProviderID, providerInfo: ProviderInfo?, hostSettings: HostSettings?, catalog: [ModelInfo]
    ) -> AgentSettings {
        let own = SettingsModel.agentDefaults(project, provider: providerInfo)
        func value(_ field: Field) -> String? {
            own[field] ?? inherited(field, provider: provider, providerInfo: providerInfo, hostSettings: hostSettings, catalog: catalog)?.value
        }
        return AgentSettings(model: value(.model), effort: value(.effort), permissionMode: value(.permissionMode))
    }

    /// A project picker's Default entry: "Default (Opus, host default)", or "Default" when nothing is known.
    public static func projectDefaultLabel(
        _ field: Field, provider: ProviderID, providerInfo: ProviderInfo?, hostSettings: HostSettings?, catalog: [ModelInfo],
        choices: Choices
    ) -> String {
        guard let (value, source) = inherited(field, provider: provider, providerInfo: providerInfo, hostSettings: hostSettings, catalog: catalog)
        else { return String(localized: "Default", bundle: #bundle) }
        let shown = choices.label(field, value)
        let from = switch source {
        case .globalConfig: String(localized: "global config", bundle: #bundle)
        case .host: String(localized: "host default", bundle: #bundle)
        case .cli: String(localized: "CLI", bundle: #bundle)
        }
        return String(localized: "Default (\(shown), \(from))", bundle: #bundle)
    }

    /// What one provider's host default pickers offer: its catalog (Claude: built-in aliases while unknown) without the
    /// `default` alias (the Default entry is the CLI's), its efforts, its default modes; each list keeps the current value when it doesn't name it.
    public struct Choices: Equatable, Sendable {
        public let models: [ModelInfo]
        public let efforts: [String]
        public let modes: [String]
        private let base: ProviderChoices

        public init(provider: ProviderInfo?, catalog: [ModelInfo], current: AgentSettings) {
            base = ProviderChoices(provider: provider)
            let offered = base.models(catalog: catalog).filter { $0.value != StatusBarModel.defaultModelValue }
            models = SettingsModel.modelChoices(offered, current: current.model)
            efforts = SettingsModel.choices(base.efforts, current: current.effort)
            modes = SettingsModel.choices(base.defaultModes, current: current.permissionMode)
        }

        /// A value as its picker names it: the model's display name, the effort's or mode's label.
        public func label(_ field: Field, _ value: String) -> String {
            switch field {
            case .model: (models.first { $0.value == value } ?? models.first { $0.resolvedModel == value })?.displayName ?? value
            case .effort: StatusBarModel.effortLabel(value)
            case .permissionMode: base.label(forMode: value)
            }
        }

        /// The Default entry of a host picker: what the CLI applies, "Opus 5.5 (CLI)", or "CLI default" while unknown.
        public func cliDefaultLabel(_ field: Field, cli: AgentSettings) -> String {
            guard let value = cli[field] else { return String(localized: "CLI default", bundle: #bundle) }
            return String(localized: "\(label(field, value)) (CLI)", bundle: #bundle)
        }
    }
}

extension AgentSettings {
    /// One field by its host setting name.
    public subscript(field: HostSettingKey.AgentDefaultField) -> String? {
        get {
            switch field {
            case .model: model
            case .effort: effort
            case .permissionMode: permissionMode
            }
        }
        set {
            switch field {
            case .model: model = newValue
            case .effort: effort = newValue
            case .permissionMode: permissionMode = newValue
            }
        }
    }
}
