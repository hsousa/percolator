import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's Settings section (#865): a row per Settings window pane (the app's list), and per host in scope and
/// provider with host defaults, "Default Model" and "Default Permission Mode" as list steps (the Agents pane's choices,
/// `AgentDefaultsPresentation.Choices`: Default = the CLI's, unattended modes never offered).
@MainActor public final class SettingsPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "settings", title: paletteText("Settings"), order: 40)

    public let id = "settings"
    public let sections = [SettingsPalettePlugin.section]
    public let scopes = [PaletteScope(id: "settings", title: paletteText("Settings"), sections: ["settings"])]
    private let panes: [PaletteSettingsPane]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(panes: [PaletteSettingsPane], source: any PaletteSource, actions: any PaletteActions) {
        self.panes = panes
        self.source = source
        self.actions = actions
    }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        let actions = actions
        let paneRows = panes.map { pane in
            PaletteItem(
                id: "settings-pane:\(pane.id)", title: paletteText("\(pane.title) Settings"), symbol: pane.symbol ?? "gearshape",
                section: Self.section.id, keywords: ["settings", "preferences"] + pane.keywords, actions: [
                    PaletteAction(id: "open", title: paletteText("Open Settings")) { actions.openSettings(pane: pane.id) },
                ])
        }
        let spans = context.targetHosts.count > 1
        let defaults = context.targetHosts.flatMap { host in
            source.agentDefaults(on: host).flatMap { entry in
                [defaultItem(.model, entry, host: host, spans: spans), defaultItem(.permissionMode, entry, host: host, spans: spans)]
            }
        }
        return paneRows + defaults
    }

    private func defaultItem(
        _ field: HostSettingKey.AgentDefaultField, _ entry: PaletteAgentDefaults, host: HostRef, spans: Bool
    ) -> PaletteItem {
        let choices = AgentDefaultsPresentation.Choices(provider: entry.info, catalog: entry.catalog, current: entry.current)
        let title = switch field {
        case .model: paletteText("\(entry.name) Default Model…")
        case .effort: paletteText("\(entry.name) Default Effort…")
        case .permissionMode: paletteText("\(entry.name) Default Permission Mode…")
        }
        let current = entry.current[field]
        let id = "agent-default:\(host.rawValue):\(entry.provider.rawValue):\(field.rawValue)"
        let page = PalettePage(id: id, title: title, content: .list(valueRows(field, entry, choices: choices, current: current, host: host, pageID: id)))
        let keywords = switch field {
        case .model: ["model", "default", "host"]
        case .effort: ["effort", "default", "host"]
        case .permissionMode: ["mode", "permission", "default", "host"]
        }
        return PaletteItem(
            id: id, title: title, subtitle: current.map { choices.label(field, $0) } ?? paletteText("Default"),
            symbol: field == .model ? "cpu" : "hand.raised", section: Self.section.id, keywords: keywords,
            host: spans ? host : nil, actions: [PaletteAction(id: "choose", title: paletteText("Choose…"), effect: .push(page))])
    }

    private func valueRows(
        _ field: HostSettingKey.AgentDefaultField, _ entry: PaletteAgentDefaults, choices: AgentDefaultsPresentation.Choices,
        current: String?, host: HostRef, pageID: String
    ) -> [PaletteItem] {
        let values: [String] = switch field {
        case .model: choices.models.map(\.value)
        case .effort: choices.efforts
        case .permissionMode: choices.modes
        }
        let actions = actions, provider = entry.provider
        let row = { (value: String?, title: String) in
            PaletteItem(
                id: "\(pageID):\(value ?? "")", title: title, symbol: value == current ? "checkmark" : nil, section: pageID,
                actions: [PaletteAction(id: "set", title: paletteText("Set")) {
                    actions.setAgentDefault(field, value, provider: provider, on: host)
                }])
        }
        return [row(nil, paletteText("Default (the CLI’s)"))] + values.map { row($0, choices.label(field, $0)) }
    }
}
