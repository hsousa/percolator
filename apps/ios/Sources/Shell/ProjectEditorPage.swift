import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The project's tile at `side` points.
struct ProjectEditorTile: View {
    let project: Project
    let icons: ProjectIconCache?
    let side: CGFloat

    var body: some View {
        let icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        let data: Data? = if case .image(let token) = icon { icons?.image(for: project.id, token: token) } else { nil }
        ProjectTile(
            icon: icon, tint: ProjectTint.shown(project.settings), image: data.map { ProjectTileImage(project: project.id, data: $0) },
            accessibilityID: "project-editor-tile")
            .environment(\.sidebarGeometry, .macTile(side: side))
    }
}

/// A project's name, colour and icon (#1583, the Mac's Edit Project), pushed from its settings page. Every choice is sent at
/// once, for the person only (the scopes are the Mac's); images are those found in the project, files are chosen on the Mac.
struct ProjectEditorPage: View {
    let host: HostConnection
    let project: ProjectID
    let icons: ProjectIconCache?
    /// Tells a failure that arrives once this page is gone.
    let onLateError: @MainActor (String) -> Void
    @State private var flow = ErrorMessage.editorFlow()
    @State private var nameError: String?

    private var store: DaemonStore { host.store }

    var body: some View {
        if let found = store.projects.first(where: { $0.id == project }) {
            form(found)
        } else {
            ContentUnavailableView("Project Unavailable", systemImage: "folder.badge.questionmark",
                                   description: Text("\(host.name) isn’t connected, or the project was removed."))
                .emptyStateFill()
        }
    }

    private func form(_ found: Project) -> some View {
        let display = SettingsModel.iconDisplay(found.settings)
        return Form {
            Section {
                HStack(alignment: .top, spacing: Spacing.m) {
                    ProjectEditorTile(project: found, icons: icons, side: 40)
                    ProjectNameField(project: found, store: store) { [flow] error in
                        let text = ErrorMessage.text(for: error)
                        if flow.isPresented { nameError = text } else { onLateError(text) }
                    }
                }
            } footer: {
                if let nameError { Text(verbatim: nameError).foregroundStyle(.statusError).accessibilityIdentifier("project-name-error") }
            }
            .onChange(of: found.name) { nameError = nil }
            Section("Color") {
                ProjectColorGrid(settings: found.settings, flow: flow, send: { try await store.setTint($0, project: found) }, onOutcome: report)
            }
            Section {
                ProjectSourceLine(.icon, source: ProjectIdentitySource.icon(of: found)) { apply { try await store.resetIcon(project) } }
                IconChooser(
                    tabs: IconPickerModel.projectTabs(emoji: store.supportsEmojiIcons),
                    tab: Binding(get: { flow.chosenTab ?? IconPickerModel(display: display).tab }, set: { flow.chosenTab = $0; flow.clearError() }),
                    current: IconChoice(display), tint: ProjectTint.shown(found.settings).map { ProjectTint.color(hex: $0) } ?? .gray
                ) { choice in
                    guard let picked = choice.projectIcon else { return }
                    apply { try await store.setIcon(picked, project: project, scope: .useUser) }
                } images: {
                    ProjectImageGrid(project: found, icons: icons, flow: flow) {
                        Task { await flow.search(project, store: store) }
                    } onPick: { image in
                        Task { report(await flow.pick(image, project: project, scope: .useUser, store: store)) }
                    }
                }
            } header: {
                Text("Icon")
            } footer: {
                if let error = flow.errorText { Text(verbatim: error).foregroundStyle(.statusError).accessibilityIdentifier("icon-picker-error") }
            }
            Section {
                Button("Reset to Default") {
                    flow.customTint = nil // still waiting: it would come after the reset
                    apply { try await store.resetAppearance(of: project, ownOnly: true) }
                }
                    .disabled(found.settings?[.tint].user == nil && found.settings?[.icon].user == nil)
                    .accessibilityIdentifier("icon-picker-reset")
            } footer: {
                Text("Clears the color and the icon you chose.")
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Edit Project")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("project-editor")
        .onAppear { flow.isPresented = true }
        .onDisappear { flow.isPresented = false }
    }

    private func apply(_ work: @escaping @MainActor () async throws -> Void) {
        Task { report(await flow.run(work)) }
    }

    private func report(_ outcome: IconPickerFlow.Outcome) {
        guard outcome == .failed, !flow.isPresented, let text = flow.errorText else { return }
        onLateError(text)
        flow.clearError()
    }
}
