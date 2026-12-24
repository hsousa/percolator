import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Panels for the picked host (#1429, `panels-pane`): its bundled and own panels (`PanelSettingsSections`),
/// each pushing its page (`SettingsPage.panel`). Overrides are host settings written through `HostSettingEditor`; a
/// project's own panels live on its project page. Hidden content before protocol 213 (`panel.catalog`).
struct PanelsPane: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @Environment(SettingsHistory.self) private var history
    @State private var editor: HostSettingEditor
    @State private var model: PanelSettingsModel

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
        _model = State(initialValue: PanelSettingsModel(store: store, scope: .host))
    }

    var body: some View {
        let store = host.store
        HostSettingsPaneShell(paneID: "panels-pane", loadingID: "panels-loading", isLoading: store.hostSettings == nil, editor: editor) {
            Form {
                if store.supports(method: "panel.catalog") {
                    PanelSettingsSections(model: model, settings: store.panelSettings(for: model.scope), editable: !readOnly, run: run) { row in
                        NavigationLink(value: SettingsPage.panel(row.name)) { PanelSettingsRowLabel(row: row) }
                    }
                } else {
                    Text("This host's Percolator is too old to list its panels here.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .navigationDestination(for: SettingsPage.self) { page in
            if case .panel(let name) = page {
                HostPanelPage(host: host, name: name).environment(\.hostPaneReadOnly, readOnly)
                    .toolbar { SettingsNavigationToolbar(history: history) }
            }
        }
        // Again on return from a panel's page: its last run may be newer.
        .task(id: history.pages.isEmpty) { if history.pages.isEmpty { await model.load() } }
    }

    private func run(_: String, _ work: @escaping @MainActor () async throws -> Void) {
        Self.run(work, editor: editor, readOnly: readOnly)
    }

    static func run(_ work: @escaping @MainActor () async throws -> Void, editor: HostSettingEditor, readOnly: Bool) {
        guard !readOnly else { return }
        Task { do { try await work() } catch { editor.refuse(ErrorMessage.text(for: error)) } }
    }
}

/// One host panel's page (`SettingsPage.panel`). Its own editor and shell: a refusal alerts here, not on the pane this
/// page covers.
private struct HostPanelPage: View {
    let host: HostScope
    let name: String
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var editor: HostSettingEditor

    init(host: HostScope, name: String) {
        self.host = host
        self.name = name
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        HostSettingsPaneShell(paneID: "panel-settings-detail", loadingID: "panel-settings-loading", isLoading: false, editor: editor) {
            PanelSettingsDetail(
                store: host.store, scope: .host, name: name, editable: !readOnly,
                run: { PanelsPane.run($1, editor: editor, readOnly: readOnly) },
                reveal: host.ref == .local ? { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)]) } : nil)
        }
        .navigationBarBackButtonHidden() // the window toolbar has Back and Forward (`SettingsView`)
    }
}
