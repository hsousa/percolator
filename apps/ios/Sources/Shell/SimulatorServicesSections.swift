import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A host's simulator service defaults (#1324, ADR 0045; the Mac's Settings > Build Queue twin): one toggle per group
/// writing `simulators.services.<id>` through `host.setSetting`, Reset removing it. Hidden while the host doesn't report
/// them (older daemon). The new value arrives by the `host.settings` event, so the rows show what the host holds.
struct HostSimulatorServicesSection: View {
    let host: HostConnection
    @State private var errorMessage: String?
    @State private var writes = 0

    var body: some View {
        if let groups = SimulatorServicesPresentation.hostGroups(host.store.hostSettings?.simulatorServices) {
            Section {
                SimulatorServiceRows(
                    groups: groups, resetTitle: SimulatorServicesPresentation.resetToBuiltIn,
                    set: { id, running in write(SimulatorServicesPresentation.hostWrite(id, running: running)) },
                    reset: { id in write(SimulatorServicesPresentation.hostReset(id)) })
                SimulatorServicesError(message: errorMessage)
            } header: {
                Text(verbatim: SimulatorServicesPresentation.hostTitle)
            } footer: {
                Text(verbatim: SimulatorServicesPresentation.hostFooter)
            }
        }
    }

    private func write(_ change: (key: String, value: HostSettingValue)) {
        let store = host.store
        writes += 1
        let mine = writes
        Task {
            let refusal: String?
            do {
                try await store.setHostSetting(change.key, change.value)
                refusal = nil
            } catch {
                refusal = ErrorMessage.text(for: error)
            }
            // Only the newest write's outcome: an older one finishing late never shows or hides a refusal.
            if mine == writes { errorMessage = refusal }
        }
    }
}

/// A project's simulator services (#1324; the Mac's project settings twin): each group's value in force beside what the
/// host gives it, written to the project's shared `.percolator.json` (`ProjectSimulatorServicesModel`), and when a change
/// applies (`project-sim-services-applies`). `ProjectSettingsPage` owns the model and reads it (`shows`, `loadKey`): a
/// `.task` on a `Section` in a `Form` would ride on its lazy rows and run again as they scroll back.
struct ProjectSimulatorServicesSection: View {
    let host: HostConnection
    let model: ProjectSimulatorServicesModel
    @State private var errorMessage: String?
    @State private var writes = 0

    /// Protocol 186+, a git project, the host connected and not the demo.
    @MainActor static func shows(_ host: HostConnection, project: Project) -> Bool {
        project.isGitRepository && !host.isDemo && HostSettingsPageModel(host).showsHostSections
            && host.store.supports(method: "project.simulatorServices")
    }

    /// The page reloads when this changes: the inherited values move with the host's defaults.
    @MainActor static func loadKey(_ host: HostConnection) -> [SimulatorServicesState.Service]? {
        host.store.hostSettings?.simulatorServices
    }

    var body: some View {
        let store = host.store
        Section {
            if let state = model.state {
                SimulatorServiceRows(
                    groups: SimulatorServicesPresentation.projectGroups(state, host: store.hostSettings?.simulatorServices),
                    resetTitle: SimulatorServicesPresentation.resetToHost,
                    set: { id, running in write(id, running: running) },
                    reset: { id in write(id, running: nil) })
            } else if let failure = model.failure {
                Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("project-sim-services-failure")
            } else {
                Text("Loading…").foregroundStyle(.secondary)
            }
            if let applies = model.applies {
                Label(applies, systemImage: "arrow.clockwise")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("project-sim-services-applies")
            }
            SimulatorServicesError(message: errorMessage)
        } header: {
            Text(verbatim: SimulatorServicesPresentation.hostTitle)
        } footer: {
            Text(verbatim: SimulatorServicesPresentation.projectFooter)
        }
    }

    /// `running` nil = Use Host Default (the key leaves the shared file).
    private func write(_ id: String, running: Bool?) {
        writes += 1
        let mine = writes
        Task { [model] in
            let refusal: String?
            do {
                try await model.write(id, running: running)
                refusal = nil
            } catch {
                refusal = ErrorMessage.text(for: error)
            }
            if mine == writes { errorMessage = refusal }
        }
    }
}

/// The rows both sections show: a toggle per group (`sim-service-<id>`), its effect and facts (`-origin`), suggestions,
/// drift and Reset (`-reset`); subgroups behind a disclosure (`-subgroups`).
private struct SimulatorServiceRows: View {
    let groups: [SimulatorServicesPresentation.Group]
    let resetTitle: String
    let set: (String, Bool) -> Void
    let reset: (String) -> Void

    var body: some View {
        ForEach(groups) { group in
            row(group.row)
            if !group.subgroups.isEmpty {
                DisclosureGroup {
                    ForEach(group.subgroups) { row($0) }
                } label: {
                    Text(verbatim: group.partsTitle)
                }
                .accessibilityIdentifier("\(group.row.accessibilityID)-subgroups")
            }
        }
    }

    private func row(_ row: SimulatorServicesPresentation.Row) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Toggle(isOn: Binding(get: { row.running }, set: { set(row.id, $0) })) {
                Text(verbatim: row.name)
            }
            .accessibilityIdentifier(row.accessibilityID)
            Group {
                Text(verbatim: row.effect)
                Text(verbatim: row.facts)
                    .accessibilityIdentifier("\(row.accessibilityID)-origin")
                ForEach(row.suggestions, id: \.self) { suggestion in
                    Label(String(localized: "Suggested by \(suggestion)"), systemImage: "lightbulb")
                }
                if let drift = row.drift { Label(drift, systemImage: "exclamationmark.triangle") }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if row.canReset {
                // Borderless: a plain button in a Form row takes taps anywhere in the row, the toggle's too.
                Button(resetTitle) { reset(row.id) }
                    .buttonStyle(.borderless)
                    .font(.footnote)
                    .accessibilityIdentifier("\(row.accessibilityID)-reset")
            }
        }
    }
}

/// The last write's refusal under the rows.
private struct SimulatorServicesError: View {
    let message: String?

    var body: some View {
        if let message {
            Text(verbatim: message)
                .font(.footnote)
                .foregroundStyle(Color.statusError)
                .accessibilityIdentifier("sim-services-error")
        }
    }
}
