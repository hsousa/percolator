import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A booted simulator's page in the Build Queue sheet (#1308, `slot-simulator-screen`): the Mac popover's content as a
/// list. Open in Session closes the sheet on the session's simulator tab.
struct SlotSimulatorScreen: View {
    let udid: String
    let scope: HostScope
    let section: SlotSimulatorSection
    /// Closes the sheet.
    let done: () -> Void

    var body: some View {
        let store = scope.store
        SlotSimulatorDetailReader(
            udid: udid, slots: scope.slots, section: section, sessionName: { [store] in store.session($0)?.name },
            source: { [weak store] in store?.client }, content: { state in
                List {
                    Section {
                        SlotSimulatorDetailHeader(state, showsRefreshMark: false)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                    if let summary = state.summary { figures(state, summary) }
                    details(state)
                    actions(state)
                }
                .listStyle(.insetGrouped)
        })
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done)
                    .accessibilityIdentifier("slot-simulator-done")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("slot-simulator-screen")
    }

    private func figures(_ state: SlotSimulatorDetailState, _ summary: SlotSampleSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: summary.line).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("slot-simulator-summary")
                SlotSampleCharts(samples: state.samples, summary: summary, window: state.window)
                    .accessibilityIdentifier("slot-simulator-chart")
                HStack {
                    Text("−15 min")
                    Spacer()
                    Text("now")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            }
        }
    }

    private func details(_ state: SlotSimulatorDetailState) -> some View {
        Section("Details") {
            if let session = state.detail.sessionName { row("Session", session, "session") }
            if let app = state.foregroundBundleID { row("Running app", app, "app") }
            if let booted = state.detail.bootedShort { row("Booted", booted, "booted") }
            row("Next", state.detail.nextShort, "next")
        }
    }

    private func row(_ label: LocalizedStringKey, _ value: String, _ id: String) -> some View {
        LabeledContent(label) { Text(verbatim: value) }
            .accessibilityIdentifier("slot-simulator-\(id)")
    }

    private func actions(_ state: SlotSimulatorDetailState) -> some View {
        let device = state.device
        return Section {
            if state.detail.showsOpenInSession, let open = section.onShowSession {
                Button("Open in Session") { open(device) }
                    .accessibilityIdentifier("slot-simulator-open-session")
            }
            if section.support.keep, let keep = section.onKeep {
                Button("Keep Booted for 30 Minutes") { keep(device) }
                    .accessibilityIdentifier("slot-simulator-keep")
            }
            if section.support.shutDown, let shutDown = section.onShutDown {
                Button("Shut Down", role: .destructive) { shutDown(device) }
                    .accessibilityIdentifier("slot-simulator-shutdown")
            }
        }
    }
}
