import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A host's simulator service defaults (#1324, ADR 0045; the Mac's `SimulatorServicesPage` twin): one section per group
/// writing `simulators.services.<id>` through `host.setSetting`, Reset removing it. The new values arrive by the
/// `host.settings` event, so the rows show what the host holds.
struct HostSimulatorServicesPage: View {
    let host: HostConnection
    @State private var errorMessage: String?
    @State private var writes = 0

    var body: some View {
        let groups = SimulatorServicesPresentation.hostGroups(host.store.hostSettings?.simulatorServices) ?? []
        Form {
            Section {
                Text(verbatim: SimulatorServicesPresentation.hostFooter).foregroundStyle(.secondary)
                SimulatorServicesError(message: errorMessage)
            }
            SimulatorServiceGroups(
                groups: groups, resetTitle: SimulatorServicesPresentation.resetToBuiltIn,
                set: { id, running in write(SimulatorServicesPresentation.hostWrites(id, running: running, in: groups)) },
                reset: { id in write(SimulatorServicesPresentation.hostReset(id, in: groups)) })
        }
        .animation(.default, value: groups.map(\.showsParts))
        .navigationTitle(SimulatorServicesPresentation.hostTitle)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("host-sim-services")
    }

    private func write(_ changes: [(key: String, value: HostSettingValue)]) {
        let store = host.store
        writes += 1
        let mine = writes
        Task {
            let refusal: String?
            do {
                for change in changes { try await store.setHostSetting(change.key, change.value) }
                refusal = nil
            } catch {
                refusal = ErrorMessage.text(for: error)
            }
            // Only the newest write's outcome: an older one finishing late never shows or hides a refusal.
            if mine == writes { errorMessage = refusal }
        }
    }
}

/// A project's simulator services (#1324; the Mac's project page twin): each group's value in force beside what the host
/// gives it, written to the project's shared `.percolator.json` (`ProjectSimulatorServicesModel`), and when a change
/// applies (`project-sim-services-applies`).
struct ProjectSimulatorServicesPage: View {
    let host: HostConnection
    @State private var model: ProjectSimulatorServicesModel
    @State private var errorMessage: String?
    @State private var writes = 0

    init(host: HostConnection, project: ProjectID) {
        self.host = host
        _model = State(initialValue: ProjectSimulatorServicesModel(store: host.store, project: project))
    }

    /// Protocol 186+, a git project, the host connected and not the demo.
    @MainActor static func shows(_ host: HostConnection, project: Project) -> Bool {
        project.isGitRepository && !host.isDemo && HostSettingsPageModel(host).showsHostSections
            && host.store.supports(method: "project.simulatorServices")
    }

    var body: some View {
        let store = host.store
        let groups = model.state.map {
            SimulatorServicesPresentation.projectGroups($0, host: store.hostSettings?.simulatorServices)
        }
        Form {
            Section {
                Text(verbatim: SimulatorServicesPresentation.projectFooter).foregroundStyle(.secondary)
                if groups == nil {
                    if let failure = model.failure {
                        Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary)
                            .accessibilityIdentifier("project-sim-services-failure")
                    } else {
                        Text("Loading…").foregroundStyle(.secondary)
                    }
                }
                if let applies = model.applies {
                    Label(applies, systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("project-sim-services-applies")
                }
                SimulatorServicesError(message: errorMessage)
            }
            SimulatorServiceGroups(
                groups: groups ?? [], resetTitle: SimulatorServicesPresentation.resetToHost,
                set: { id, running in
                    write(SimulatorServicesPresentation.projectChange(id, running: running, in: groups ?? []))
                },
                reset: { id in write(SimulatorServicesPresentation.projectChange(id, running: nil, in: groups ?? [])) })
        }
        .animation(.default, value: groups?.map(\.showsParts))
        // Again when the host's defaults change: the inherited values move with them.
        .task(id: store.hostSettings?.simulatorServices) { [model] in await model.load() }
        .navigationTitle(SimulatorServicesPresentation.hostTitle)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("project-sim-services")
    }

    private func write(_ change: SimulatorServicesPresentation.ProjectChange) {
        writes += 1
        let mine = writes
        Task { [model] in
            let refusal: String?
            do {
                try await model.write(change)
                refusal = nil
            } catch {
                refusal = ErrorMessage.text(for: error)
            }
            if mine == writes { errorMessage = refusal }
        }
    }
}

/// The rows both pages show, a section per group: its toggle (`sim-service-<id>`) then, while any of it runs, its parts;
/// each with effect and facts (`-origin`), suggestions, drift and Reset (`-reset`).
private struct SimulatorServiceGroups: View {
    let groups: [SimulatorServicesPresentation.Group]
    let resetTitle: String
    let set: (String, Bool) -> Void
    let reset: (String) -> Void

    var body: some View {
        ForEach(groups) { group in
            Section {
                row(group.row)
                if group.showsParts {
                    ForEach(group.subgroups) { part in
                        row(part).padding(.leading, Spacing.l)
                    }
                }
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
                if !row.facts.isEmpty {
                    Text(verbatim: row.facts)
                        .accessibilityIdentifier("\(row.accessibilityID)-origin")
                }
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
