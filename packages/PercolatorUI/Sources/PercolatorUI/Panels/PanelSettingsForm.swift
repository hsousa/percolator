import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel's settings (#1568), the same on its Settings page and in a tab's sheet: which file a change goes to ("Save changes
/// to", `panel-settings-level`, only where there is a choice), its props, and its refresh. Each row shows the value as the chosen
/// level has it, set there or inherited, where it comes from, and Reset while that level sets it. Sections for a `Form`.
struct PanelSettingsForm: View {
    let info: PanelInfo
    let model: PanelSettingsModel
    let store: DaemonStore
    /// The props of the tab the form was opened from: they win over every level.
    var tab: [String: JSONValue]?
    let editable: Bool
    let run: PanelSettingsRun
    @State private var chosen: PanelSettingsPresentation.Level?

    var body: some View {
        // Read live: a write's new value arrives by the store's event or answer (a refusal leaves the old one shown).
        let settings = store.panelSettings(for: model.scope)
        let levels = PanelSettingsPresentation.levels(model.scope, settings: settings)
        let level = Self.level(chosen, of: levels, scope: model.scope)
        let canSet = editable && store.canSetPanelSettings(at: level)
        let audience = PanelSettingsText.audience(level, scope: model.scope, hasProjectFiles: settings.hasProjectFiles)
        if levels.count > 1 {
            Section {
                Picker(loc("Save changes to"), selection: Binding(get: { level }, set: { chosen = $0 })) {
                    ForEach(levels) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("panel-settings-level")
            } header: {
                Text(loc("Save changes to"))
            } footer: {
                Text(verbatim: audience).accessibilityIdentifier("panel-settings-audience")
            }
        }
        PanelPropsSections(info: info, model: model, settings: settings, level: level, tab: tab, editable: canSet, run: run)
        if info.error == nil {
            PanelRefreshSection(
                info: info, model: model, settings: settings, level: level, editable: canSet, audience: levels.count > 1 ? nil : audience, run: run)
        }
    }

    /// The level shown: the chosen one while it is still offered.
    static func level(
        _ chosen: PanelSettingsPresentation.Level?, of levels: [PanelSettingsPresentation.Level], scope: PanelSettingsPresentation.Scope
    ) -> PanelSettingsPresentation.Level {
        chosen.flatMap { levels.contains($0) ? $0 : nil } ?? scope.startLevel
    }
}

/// The refresh while hidden and the interval, as edited at one level.
private struct PanelRefreshSection: View {
    let info: PanelInfo
    let model: PanelSettingsModel
    let settings: PanelSettingsValues
    let level: PanelSettingsPresentation.Level
    let editable: Bool
    let audience: String?
    let run: PanelSettingsRun

    var body: some View {
        let mode = PanelSettingsPresentation.refreshMode(info, scope: model.scope, level: level, settings: settings)
        let every = PanelSettingsPresentation.refreshInterval(info, scope: model.scope, level: level, settings: settings)
        Section {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Picker(loc("Refresh every"), selection: Binding<Int?>(get: { every.value }, set: { if let seconds = $0 { setInterval(seconds) } })) {
                    if every.value == nil { Text(loc("Never")).tag(Int?.none) }
                    ForEach(PanelSettingsPresentation.intervalChoices(current: every.value), id: \.self) { seconds in
                        Text(verbatim: PanelSettingsPresentation.interval(seconds)).tag(Int?.some(seconds))
                    }
                }
                .disabled(!editable)
                .accessibilityIdentifier("panel-settings-interval")
                PanelSettingSource(
                    identifier: "panel-settings-interval", source: every.source,
                    overridden: every.override.map { ($0.by, PanelSettingsPresentation.interval($0.value)) }, isSet: every.isSet, editable: editable
                ) { setInterval(nil) }
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Picker(loc("While hidden"), selection: Binding<PanelRefreshMode?>(get: { mode.value }, set: { if let mode = $0 { setMode(mode) } })) {
                    ForEach(PanelRefreshMode.allCases, id: \.self) { mode in
                        Text(verbatim: PanelSettingsPresentation.modeTitle(mode)).tag(PanelRefreshMode?.some(mode))
                    }
                }
                .disabled(!editable)
                .accessibilityIdentifier("panel-settings-refresh")
                PanelSettingSource(
                    identifier: "panel-settings-refresh", source: mode.source,
                    overridden: mode.override.map { ($0.by, PanelSettingsPresentation.modeTitle($0.value)) }, isSet: mode.isSet, editable: editable
                ) { setMode(nil) }
            }
        } header: {
            Text(loc("Background refresh"))
        } footer: {
            if let audience { Text(verbatim: audience).accessibilityIdentifier("panel-settings-audience") }
        }
    }

    private func setInterval(_ seconds: Int?) {
        run("every") { [model, info, level] in try await model.setInterval(info.name, seconds, at: level) }
    }

    private func setMode(_ mode: PanelRefreshMode?) {
        run("refresh") { [model, info, level] in try await model.setRefresh(info.name, mode, at: level) }
    }
}

private func loc(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
