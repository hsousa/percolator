import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project setting row: the control with its scope column and, for an override, the "Overrides Shared" line under it.
/// Scope rules: Client `SettingScope`.
struct ScopedSettingRow<Control: View>: View {
    let title: LocalizedStringKey
    let key: ProjectSettingKey
    let project: Project
    let scene: SceneModel
    let host: HostScope
    var fixedSize = true
    @ViewBuilder let control: () -> Control

    var body: some View {
        let scope = SettingScope(settings: project.settings, key: key)
        let action = scopeAction(scope, project: project.id, scene: scene, store: host.store)
        LabeledContent(title) {
            HStack(spacing: Spacing.m) {
                if fixedSize { control().labelsHidden().fixedSize() } else { control().labelsHidden() }
                ScopeAccessory(scope: scope, perform: action)
            }
        }
        OverrideLine(scope: scope, perform: action)
    }
}

/// Sends a row's edit (nil: nothing changes); a refusal shows in the window's alert.
@MainActor func sendSetting(_ write: SettingWrite?, project: ProjectID, scene: SceneModel, store: DaemonStore) {
    guard let write else { return }
    perform(scene) { try await store.updateProjectSetting(project, write) }
}
