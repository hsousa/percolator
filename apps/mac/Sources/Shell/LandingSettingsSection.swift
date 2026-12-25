import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// How and when the project's work lands (#1598, ADR 0065), git projects only: `landing.method` and `landing.when` with their
/// scope column. Rules: Client `MergeQueueSettings`.
struct LandingSettingsSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let settings = MergeQueueSettings(project: project, queue: host.store.mergeQueue(of: project.id))
        Section {
            ScopedSettingRow(title: "How Work Lands", key: .landingMethod, project: project, scene: scene, host: host) {
                Picker("How Work Lands", selection: Binding(get: { settings.method }, set: { pick(settings.methodWrite($0)) })) {
                    ForEach(settings.methods, id: \.self) { method in
                        if let method { Text(verbatim: method.title).tag(LandingMethod?.some(method)) } else { Text("Ask the First Time").tag(LandingMethod?.none) }
                    }
                }
                .accessibilityIdentifier("settings-landing-method")
            }
            .settingDetail { detail(settings, .landingMethod, MergeQueueWords.method(settings), id: "settings-landing-method") }
            ScopedSettingRow(title: "When", key: .landingWhen, project: project, scene: scene, host: host) {
                Picker("When", selection: Binding(get: { settings.moment }, set: { pick(settings.momentWrite($0)) })) {
                    ForEach(LandingMoment.allCases, id: \.self) { moment in Text(verbatim: moment.title).tag(moment) }
                }
                .accessibilityIdentifier("settings-landing-when")
            }
            .settingDetail { detail(settings, .landingWhen, MergeQueueWords.moment(settings), id: "settings-landing-when") }
        } header: {
            Text("Landing")
        } footer: {
            Text("What you ask an agent for directly goes before this. A running agent follows a change from its next start.")
        }
    }

    @ViewBuilder private func detail(_ settings: MergeQueueSettings, _ key: ProjectSettingKey, _ words: String, id: String) -> some View {
        if settings.isWithheld(key) {
            WithheldNote(id: "\(id)-withheld")
        } else if let difference = settings.branchDifference(key) {
            Text(verbatim: MergeQueueWords.difference(difference)).accessibilityIdentifier("\(id)-branch")
        } else {
            Text(verbatim: words).accessibilityIdentifier("\(id)-detail")
        }
    }

    private func pick(_ write: SettingWrite?) {
        sendSetting(write, project: project.id, scene: scene, store: host.store)
    }
}
