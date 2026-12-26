import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Whether test runs mute the host's simulators (#1612, `simulators.muteDuringTests`), in its settings page; hidden for a
/// host that doesn't know it.
struct HostSimulatorMuteSection: View {
    let host: HostConnection

    var body: some View {
        if let mutes = SimulatorMuteSetting(host: host.store.hostSettings).isOn {
            let store = host.store
            SimulatorMuteToggle(isOn: mutes, detail: SimulatorMuteSetting.hostDetail, scope: nil, id: "host-settings-sim-mute") { on in
                try await store.setHostSetting(HostSettingKey.simulatorsMuteDuringTests, .bool(on))
            }
        }
    }
}

/// The project's own value, written to the User layer, with where the one in force comes from.
struct ProjectSimulatorMuteSection: View {
    let host: HostConnection
    let project: Project

    /// A git project of a host that knows the setting, connected and not the demo.
    @MainActor static func shows(_ host: HostConnection, project: Project) -> Bool {
        project.isGitRepository && !host.isDemo && HostSettingsPageModel(host).showsHostSections && SimulatorMuteSetting(project: project).isOn != nil
    }

    var body: some View {
        let setting = SimulatorMuteSetting(project: project)
        let store = host.store
        SimulatorMuteToggle(
            isOn: setting.isOn ?? true, detail: SimulatorMuteSetting.projectDetail,
            scope: SettingScope(settings: project.settings, key: .muteSimulatorsDuringTests), id: "project-settings-sim-mute"
        ) { [id = project.id] on in
            if let write = setting.write(on) { _ = try await store.updateProjectSetting(id, write) }
        }
    }
}

private struct SimulatorMuteToggle: View {
    let isOn: Bool
    let detail: String
    let scope: SettingScope?
    let id: String
    let write: @MainActor (Bool) async throws -> Void
    @State private var errorMessage: String?

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { isOn }, set: { send($0) })) { Text(verbatim: SimulatorMuteSetting.title) }
                .accessibilityIdentifier(id)
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.footnote)
                    .foregroundStyle(Color.statusError)
                    .accessibilityIdentifier("\(id)-error")
            }
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(verbatim: detail)
                if let scope {
                    Label(scope.help, systemImage: scope.symbolName).accessibilityIdentifier(scope.accessibilityID)
                }
            }
        }
    }

    private func send(_ on: Bool) {
        Task {
            do {
                try await write(on)
                errorMessage = nil
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
