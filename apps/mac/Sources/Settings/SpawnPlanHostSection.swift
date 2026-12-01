import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host's spawn consent (#1069, ADR 0032, Settings > Agents): `sessions.planApproval` (whether agents' plans ask the
/// person) and `sessions.maxLiveChildren` (how many unfinished children one session may have) in the global config.
/// Rules: Client `PlanApprovalSetting`, `LiveChildrenSetting`. A project can override the approval in its settings.
struct SpawnPlanHostSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    let readOnly: Bool

    var body: some View {
        let approval = PlanApprovalSetting(host: host.store.hostSettings)
        let cap = LiveChildrenSetting(host: host.store.hostSettings)
        Section {
            Picker("Agents start sessions", selection: Binding(
                get: { approval.value },
                set: { value in
                    guard let next = approval.write(value) else { return }
                    Task { await editor.set(HostSettingKey.planApproval, .string(next.rawValue), readOnly: readOnly) }
                }
            )) {
                Text("After you approve their plan").tag(PlanApproval.ask)
                Text("Without asking").tag(PlanApproval.allow)
            }
            .disabled(readOnly)
            .accessibilityIdentifier("agents-plan-approval")
            LabeledContent("Unfinished sessions one session may start") {
                HStack(spacing: Spacing.s) {
                    Text(verbatim: cap.cap.formatted())
                        .monospacedDigit()
                        .id(cap.cap)
                    Stepper(value: Binding(
                        get: { cap.cap },
                        set: { value in
                            guard let next = cap.write(value) else { return }
                            Task { await editor.set(HostSettingKey.maxLiveChildren, .int(next), readOnly: readOnly) }
                        }
                    ), in: LiveChildrenSetting.range) {
                        Text("Unfinished sessions one session may start")
                    }
                    .labelsHidden()
                    .disabled(readOnly)
                    .accessibilityIdentifier("agents-max-live-children")
                    .accessibilityValue(Text(verbatim: cap.cap.formatted()))
                }
            }
        } header: {
            Text("Sessions")
        } footer: {
            Text("""
                An agent declares the sessions it will start; you approve that plan once, and it covers exactly those sessions. \
                A project can choose differently in its settings. Sessions that reported done or failed don't count toward the limit.
                """)
        }
    }
}
