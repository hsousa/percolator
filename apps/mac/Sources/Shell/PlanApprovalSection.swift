import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Whether this project's agents need the person to approve their plans to start sessions (#1069, ADR 0032): the host's
/// setting or the project's own, stored by the daemon (`project.setPlanApproval`, person-only; never a repo file, which an
/// agent could write). Rules: Client `ProjectPlanApprovalChoice`.
struct PlanApprovalSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let hostValue = PlanApprovalSetting(host: host.store.hostSettings).value
        Section {
            Picker("Agents start sessions", selection: Binding(
                get: { ProjectPlanApprovalChoice(project.planApproval) },
                set: { choice in
                    guard choice.override != project.planApproval else { return }
                    let store = host.store, id = project.id
                    Task {
                        do { try await store.setProjectPlanApproval(projectID: id, choice.override) } catch {
                            scene.errorMessage = ErrorMessage.text(for: error)
                        }
                    }
                }
            )) {
                Text(hostValue == .allow ? "Like this Mac (without asking)" : "Like this Mac (after you approve their plan)")
                    .tag(ProjectPlanApprovalChoice.host)
                Text("After you approve their plan").tag(ProjectPlanApprovalChoice.ask)
                Text("Without asking").tag(ProjectPlanApprovalChoice.allow)
            }
            .accessibilityIdentifier("settings-plan-approval")
        } header: {
            Text("Agent Sessions")
        } footer: {
            Text("Agents declare the sessions they will start. Choose whether this project's plans wait for your approval.")
        }
    }
}
