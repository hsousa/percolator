import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Panels (#1429; the Mac's Panels pane and project page twin): a host's bundled and own panels (`project`
/// nil) or a project's own and the host's with that project's values (#1516), each row pushing `PanelSettingsPage`.
/// Overrides are written through `host.setSetting` or, in a project, `project.setPanelSetting`.
struct PanelsSettingsPage: View {
    let host: HostConnection
    let project: ProjectID?
    @State private var model: PanelSettingsModel
    @State private var failures = PanelSettingsFailures()

    init(host: HostConnection, project: ProjectID?) {
        self.host = host
        self.project = project
        _model = State(initialValue: PanelSettingsModel(store: host.store, scope: project.map { .project($0) } ?? .host))
    }

    var body: some View {
        Form {
            PanelsSettingsError(message: failures.message)
            PanelSettingsSections(model: model, settings: host.store.panelSettings(for: model.scope), editable: true, run: failures.run) { row in
                NavigationLink(value: IOSSettingsRoute.panel(host.ref, row.scope, name: row.name)) { PanelSettingsRowLabel(row: row) }
            }
        }
        .navigationTitle("Panels")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("panels-settings")
        // Each time the page shows (back from a panel's page too): an approval or a newer run shows.
        .onAppear { Task { await model.load() } }
    }
}

/// One panel's page (`PanelSettingsDetail`), with Copy Path (the folder is on the host).
struct PanelSettingsPage: View {
    let host: HostConnection
    let scope: PanelSettingsPresentation.Scope
    let name: String
    @State private var failures = PanelSettingsFailures()

    var body: some View {
        PanelSettingsDetail(
            store: host.store, scope: scope, name: name, editable: true, run: failures.run, reveal: nil)
        .safeAreaInset(edge: .top) {
            if let message = failures.message {
                Text(verbatim: message).font(.footnote).foregroundStyle(.statusError).padding(.horizontal)
                    .accessibilityIdentifier("panels-settings-error")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The newest write's refusal (an older one finishing late never shows or hides one).
@MainActor @Observable
final class PanelSettingsFailures {
    private(set) var message: String?
    @ObservationIgnored private var writes = 0

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        writes += 1
        let mine = writes
        Task {
            let refusal: String?
            do {
                try await work()
                refusal = nil
            } catch {
                refusal = ErrorMessage.text(for: error)
            }
            if mine == writes { message = refusal }
        }
    }
}

private struct PanelsSettingsError: View {
    let message: String?

    var body: some View {
        if let message {
            Section {
                Text(verbatim: message).foregroundStyle(.statusError).accessibilityIdentifier("panels-settings-error")
            }
        }
    }
}
