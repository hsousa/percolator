import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UniformTypeIdentifiers

/// Project settings' first row: the project's tile and name, and Edit… (`settings-project-edit`), which opens the editor.
struct ProjectIdentityRow: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    /// Outlives the popover: the system closes it while the file panel is key, and this state survives that.
    @State private var flow = ErrorMessage.editorFlow()

    var body: some View {
        LabeledContent {
            HStack(spacing: Spacing.m) {
                Button("Edit…") { flow.isPresented = true }
                    .accessibilityIdentifier("settings-project-edit")
                    .popover(isPresented: $flow.isPresented, arrowEdge: .bottom) {
                        ProjectEditor(project: project, scene: scene, host: host, flow: flow) { flow.isPresented = true }
                    }
                HostScopeCell(id: "settings-scope-name")
            }
        } label: {
            HStack(spacing: Spacing.m) {
                // Keyed on what it shows: a grouped Form's duplicate keeps its first value otherwise (`ChangingValue`).
                ProjectEditorTile(project: project, host: host, side: SidebarMetrics.tile, accessibilityID: "settings-icon")
                    .id(project.settings?.effectiveIcon)
                ChangingValue(text: project.name, id: "settings-project-name").fontWeight(.semibold)
            }
        }
        .settingDetail {
            let lines = ProjectIdentitySource.summary(of: project)
            if !lines.isEmpty { ChangingValue(text: lines.joined(separator: "\n"), id: "settings-project-source") }
        }
    }
}

/// The project's tile at `side` points.
private struct ProjectEditorTile: View {
    let project: Project
    let host: HostScope
    let side: CGFloat
    var accessibilityID: String?

    var body: some View {
        let icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        let data: Data? = if case .image(let token) = icon { host.projectIcons.image(for: project.id, token: token) } else { nil }
        ProjectTile(
            icon: icon, tint: ProjectTint.shown(project.settings), image: data.map { ProjectTileImage(project: project.id, data: $0) },
            accessibilityID: accessibilityID)
            .environment(\.sidebarGeometry, .macTile(side: side))
    }
}

/// Edit Project (#1583; `project-editor`): the name, colour and icon of a project, from its settings and the sidebar's menu.
/// The parts are the space form's. Every choice is sent at once and the popover stays; a failure shows inline, or in the
/// window's alert once the popover is closed.
struct ProjectEditor: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    let flow: IconPickerFlow
    /// Shows the editor again: the system closes the popover while the file panel is key.
    let reopen: @MainActor () -> Void
    @State private var isDropTargeted = false

    private var store: DaemonStore { host.store }

    var body: some View {
        let display = SettingsModel.iconDisplay(project.settings)
        let tint = SettingScope(settings: project.settings, key: .tint)
        let icon = SettingScope(settings: project.settings, key: .icon)
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(alignment: .top, spacing: Spacing.m) {
                ProjectEditorTile(project: project, host: host, side: 40)
                ProjectNameField(project: project, store: store) { scene.errorMessage = ErrorMessage.text(for: $0) }
                    .textFieldStyle(.roundedBorder)
            }
            section("Color", scope: tint) {
                ProjectColorGrid(settings: project.settings, flow: flow, send: { try await store.setTint($0, project: project) }, onOutcome: report)
            }
            section("Icon", scope: icon) {
                ProjectSourceLine(.icon, source: ProjectIdentitySource.icon(of: project)) { apply { try await store.resetIcon(project.id) } }
                IconChooser(
                    tabs: IconPickerModel.projectTabs(emoji: store.supportsEmojiIcons),
                    tab: Binding(get: { flow.chosenTab ?? IconPickerModel(display: display).tab }, set: { flow.chosenTab = $0; flow.clearError() }),
                    current: IconChoice(display), tint: ProjectTint.shown(project.settings).map { ProjectTint.color(hex: $0) } ?? .gray
                ) { choice in
                    guard let picked = choice.projectIcon else { return }
                    apply { try await store.setIcon(picked, project: project.id, scope: IconPickerModel.scopeAction(for: icon)) }
                } images: { images(scope: icon) }
            }
            if let error = flow.errorText {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("icon-picker-error")
            }
            Button("Reset to Default") {
                flow.customTint = nil // still waiting: it would come after the reset
                apply { try await store.resetAppearance(of: project.id) }
            }
                .disabled(!tint.menuActions.contains(.resetToDefault) && !icon.menuActions.contains(.resetToDefault))
                .help("Clears the color and the icon")
                .accessibilityIdentifier("icon-picker-reset")
        }
        .padding(Spacing.l)
        .frame(width: 300)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-editor")
    }

    private func section(_ title: LocalizedStringKey, scope: SettingScope, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if scope.showsScopeColumn { ScopeAccessory(scope: scope, perform: scopeAction(scope, project: project.id, scene: scene, store: store)) }
            }
            content()
            if let line = scope.overrideLine {
                Text(verbatim: line).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(line)
            }
        }
    }

    private func images(scope: SettingScope) -> some View {
        ProjectImageGrid(project: project, icons: host.projectIcons, flow: flow, chooseFile: { chooseFile(scope: scope) }, search: {
            Task { await flow.search(project.id, store: store) }
        }, onPick: { image in
            Task { report(await flow.pick(image, project: project.id, scope: IconPickerModel.scopeAction(for: scope), store: store)) }
        })
        .background(isDropTargeted ? AnyShapeStyle(.tint.opacity(0.1)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        .overlay { if isDropTargeted { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 2) } }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !flow.isWorking else { return false }
            importImage(url, scope: scope)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private func chooseFile(scope: SettingScope) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SettingsModel.iconImageExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let answer = panel.runModal()
        reopen()
        flow.chosenTab = .image
        if answer == .OK, let url = panel.url { importImage(url, scope: scope) }
    }

    private func importImage(_ url: URL, scope: SettingScope) {
        apply { try await store.importIconImage(fileURL: url, project: project.id, scope: IconPickerModel.scopeAction(for: scope)) }
    }

    private func apply(_ work: @escaping @MainActor () async throws -> Void) {
        Task { report(await flow.run(work)) }
    }

    private func report(_ outcome: IconPickerFlow.Outcome) {
        guard outcome == .failed, !flow.isPresented else { return }
        scene.errorMessage = flow.errorText
        flow.clearError()
    }
}
