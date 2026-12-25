import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A stored Settings tab (#892): project settings moved to the project page, so it points there.
struct SettingsSurface: View {
    let session: Session
    let scene: SceneModel

    var body: some View {
        ContentUnavailableView {
            Label("Settings Moved", systemImage: "gearshape")
        } description: {
            Text("Project settings are on the project's page: select the project in the sidebar.")
        } actions: {
            Button("Open Project Settings") { scene.showProjectPage(session.projectID, tab: .settings) }
                .accessibilityIdentifier("settings-open-project-page")
        }
        .emptyStateFill()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-surface")
    }
}

/// The project page's Settings (#892): the project's settings form. Every change goes to the daemon and shows when its
/// event or answer comes back; a refusal shows in the window's alert.
struct ProjectSettingsForm: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trust = host.trust.status(for: project.id)?.state
        // A grouped `Form` scrolls by itself on macOS. The stack is for the pushed pages (simulator services).
        NavigationStack {
            Form {
                ProjectSettingsSection(project: project, scene: scene, host: host)
            }
            .formStyle(.grouped)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: trust)
            // Inside the stack: outside a `NavigationSplitView` (#1560) a container around a stack is dropped.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-surface")
        }
        .task(id: project.id) { await host.trust.refresh(project.id) }
    }
}

/// Runs a daemon call; a refusal shows in the window's alert.
@MainActor
func perform(_ scene: SceneModel, _ work: @escaping @MainActor () async throws -> Void) {
    Task {
        do { try await work() } catch { scene.errorMessage = ErrorMessage.text(for: error) }
    }
}

/// Runs a scope-menu or override-line action as `project.updateSetting` (#249); a refusal shows in the window's alert.
@MainActor
func scopeAction(_ scope: SettingScope, project: ProjectID, scene: SceneModel, store: DaemonStore) -> (SettingScopeAction) -> Void {
    { action in
        guard let write = scope.write(for: action) else { return }
        perform(scene) { try await store.updateProjectSetting(project, write) }
    }
}

/// Sends a picker's value as a User-scope edit (`SettingWrite.pick`); a refusal shows in the window's alert.
@MainActor
private func pick(_ value: ProjectSettingValue?, key: ProjectSettingKey, project: Project, scene: SceneModel, store: DaemonStore) {
    let write = SettingWrite.pick(value, key: key, in: project.settings)
    perform(scene) { [id = project.id] in try await store.updateProjectSetting(id, write) }
}

@MainActor
private func revealInFinder(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

/// A `LabeledContent` value that changes while shown. In a grouped `Form` on macOS a row's content shows up twice in the
/// accessibility tree, and the copy that carries the identifier keeps its first value: after a rename or a trust change
/// it still read the old text while the visible one, with no identifier, showed the new. Keyed by its text, the value
/// is a new view when the text changes, so no copy keeps the old one.
struct ChangingValue: View {
    let text: String
    let id: String

    var body: some View {
        Text(verbatim: text)
            .accessibilityIdentifier(id)
            .id(text)
    }
}

/// A path with a Reveal in Finder button beside it. The path is on the host's Mac, so only This Mac's can be revealed.
private struct PathValue: View {
    let path: String
    let canReveal: Bool
    let revealID: String

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: path)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            if canReveal {
                Button("Reveal in Finder", systemImage: "magnifyingglass.circle") { revealInFinder(path) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Reveal in Finder")
                    .accessibilityIdentifier(revealID)
            }
        }
    }
}

// MARK: - Project

private struct ProjectSettingsSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    /// The name field's text: the project's name until edited, committed on Return or when the field loses focus.
    @State private var name = ""
    /// The name the field was last seeded or committed with: text still equal to it was not edited, so it never
    /// overwrites a rename made elsewhere.
    @State private var baseline = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let tint = SettingScope(settings: project.settings, key: .tint)
        let icon = SettingScope(settings: project.settings, key: .icon)
        let tintAction = scopeAction(tint, project: project.id, scene: scene, store: host.store)
        let iconAction = scopeAction(icon, project: project.id, scene: scene, store: host.store)
        Section {
            LabeledContent("Name") {
                HStack(spacing: Spacing.m) {
                    nameField
                    HostScopeCell(id: "settings-scope-name")
                }
            }
            LabeledContent("Path") {
                HStack(spacing: Spacing.m) {
                    PathValue(path: project.path, canReveal: host.ref == .local, revealID: "settings-project-reveal")
                    EmptyScopeCell()
                }
            }
            LabeledContent("Tint") {
                HStack(alignment: .top, spacing: Spacing.m) {
                    TintPicker(project: project, scene: scene, host: host, alignment: .trailing)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("settings-tint")
                    ScopeAccessory(scope: tint, perform: tintAction)
                }
            }
            OverrideLine(scope: tint, perform: tintAction)
            LabeledContent("Icon") {
                HStack(spacing: Spacing.m) {
                    IconTileButton(project: project, host: host, scope: icon) {
                        // Inline in the picker (a failure shows as `icon-picker-error`), never the window alert.
                        guard let write = icon.write(for: .resetToDefault) else { return }
                        try await host.store.updateProjectSetting(project.id, write)
                    }
                    ScopeAccessory(scope: icon, perform: iconAction)
                }
            }
            OverrideLine(scope: icon, perform: iconAction)
        } header: {
            Text("Project")
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("The name, tint and icon apply to the whole project.")
                if let note = SettingsModel.localFileNote(project.settings) {
                    Text(verbatim: note).accessibilityIdentifier("settings-local-file-tracked")
                }
            }
        }
        AgentDefaultsSection(project: project, scene: scene, host: host)
        PlanApprovalSection(project: project, scene: scene, host: host)
        ProjectXcodeSection(project: project, scene: scene, host: host)
        ProjectUITestsScreenSection(project: project, scene: scene, host: host)
        if project.isGitRepository {
            DefaultWorkspaceSection(project: project, scene: scene, host: host)
            CompactionSection(project: project, scene: scene, host: host)
            WorktreePoolSection(project: project, scene: scene, host: host)
            if WorktreeSetupSettings.shows(project) { WorktreeSetupSection(project: project, scene: scene, host: host) }
            if WorktreeSetupSettings.shows(project), host.store.supportsMergeQueue {
                if host.store.supportsLanding { LandingSettingsSection(project: project, scene: scene, host: host) }
                MergeQueueSettingsSection(project: project, scene: scene, host: host)
            }
            ProjectSimulatorServicesSection(project: project, scene: scene, host: host)
            DiskSection(project: project, scene: scene, host: host)
        }
        ProjectPanelsSection(project: project, scene: scene, host: host)
        CommandsSection(project: project, scene: scene, host: host)
        RemoveProjectSection(project: project, scene: scene, host: host)
    }

    private var nameField: some View {
        TextField("Name", text: $name)
            .labelsHidden()
            .focused($nameFocused)
            .onSubmit(commitName)
            .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
            // A tab closed (or the session switched) while the field is focused never blurs it; the baseline keeps a
            // blur after this from sending the name twice.
            .onDisappear(perform: commitName)
            .onChange(of: project.name, initial: true) { _, current in
                guard !nameFocused else { return }
                name = current
                baseline = current
            }
            .accessibilityIdentifier("settings-project-name")
    }

    /// Sends an edited, non-empty name; anything else (empty, untouched) shows the project's current name.
    private func commitName() {
        switch SettingsModel.projectNameCommit(name, baseline: baseline) {
        case .revert:
            name = project.name
            baseline = project.name
        case .send(let committed):
            let previous = baseline
            name = committed
            baseline = committed // a blur right after Return doesn't send it again
            Task { [scene, store = host.store, id = project.id] in
                do { _ = try await store.renameProject(id, name: committed) } catch {
                    scene.errorMessage = ErrorMessage.text(for: error)
                    baseline = previous
                    if name == committed { name = previous } // not over text typed since
                }
            }
        }
    }
}

/// The provider, account, model, effort and permission mode new agents in the project start with; "Default" leaves each
/// of the last three to the host.
private struct AgentDefaultsSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let defaults = SettingsModel.agentDefaults(project.settings, provider: host.store.settingsProvider(for: project.defaultProvider))
        let catalog = host.store.modelCatalog(for: project.defaultProvider)
        let info = host.store.providerInfo(for: project.defaultProvider)
        let choices = ProviderChoices(provider: info)
        let models = SettingsModel.modelChoices(choices.models(catalog: catalog), current: defaults.model)
        let efforts = choices.efforts
        let modes = choices.defaultModes
        let provider = project.defaultProvider ?? .claude
        let shownModel = AgentDefaultsPresentation.passedModel(
            pick: defaults.model, provider: provider, providerInfo: host.store.settingsProvider(for: provider),
            hostSettings: host.store.hostSettings, catalog: catalog)
        Section {
            LabeledContent("Provider & Account") {
                HStack(spacing: Spacing.m) {
                    ProviderAccountPicker(
                        title: "Provider & Account", id: "settings-default-account", groups: accountGroups, selection: defaultSelection,
                        onSetUp: { app.openAgentsSettings(host: host.ref, provider: $0, open: openSettings) })
                        .labelsHidden()
                    HostScopeCell(id: "settings-scope-default-account")
                }
            }
            scoped("Model", key: .model) {
                Picker("Model", selection: selection(.model, defaults.model)) {
                    Text(verbatim: inheritedLabel(.model)).tag(String?.none)
                    ForEach(models, id: \.value) { model in Text(verbatim: model.displayName).tag(String?.some(model.value)) }
                }
                .accessibilityIdentifier("settings-default-model")
            }
            if let refused = AgentDefaultsPresentation.refusedNote(
                shownModel, provider: provider, hostSettings: host.store.hostSettings, providerName: ProviderDisplay.name(for: info)
            ) {
                Label(refused, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.statusError)
                    .accessibilityIdentifier("settings-default-model-refused")
            } else if let note = AgentDefaultsPresentation.notOfferedNote(shownModel, catalog: catalog, providerName: ProviderDisplay.name(for: info)) {
                Label(note, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.statusWaitingText)
                    .accessibilityIdentifier("settings-default-model-not-offered")
            }
            scoped("Effort", key: .effort) {
                Picker("Effort", selection: selection(.effort, defaults.effort)) {
                    Text(verbatim: inheritedLabel(.effort)).tag(String?.none)
                    ForEach(SettingsModel.choices(efforts, current: defaults.effort), id: \.self) { level in
                        Text(verbatim: StatusBarModel.effortLabel(level)).tag(String?.some(level))
                    }
                }
                .accessibilityIdentifier("settings-default-effort")
            }
            scoped("Permission Mode", key: .permissionMode) {
                Picker("Permission Mode", selection: selection(.permissionMode, defaults.permissionMode)) {
                    Text(verbatim: inheritedLabel(.permissionMode)).tag(String?.none)
                    ForEach(SettingsModel.choices(modes, current: defaults.permissionMode), id: \.self) { mode in
                        Text(verbatim: choices.label(forMode: mode)).tag(String?.some(mode))
                    }
                }
                .accessibilityIdentifier("settings-default-mode")
            }
        } header: {
            Text("Agent Defaults")
        } footer: {
            Text("New sessions start with this provider and account. Default uses the host's setting (Settings > Agents), then \(ProviderDisplay.name(for: info))'s own.")
        }
        Section {
            scoped("Image Size", key: .imageSize) {
                Picker("Image Size", selection: selection(.imageSize, project.settings?.imageSize?.rawValue)) {
                    Text("Default").tag(String?.none)
                    ForEach(ImageSizeChoices.all, id: \.preset) { choice in
                        Text(verbatim: choice.title).tag(String?.some(choice.preset.rawValue))
                    }
                }
                .accessibilityIdentifier("settings-attachments-image-size")
            }
        } header: {
            Text("Attachments")
        } footer: {
            Text("The size attached images are sent at in this project. Default uses each Mac's own setting (Settings > General).")
        }
    }

    /// A Default entry naming what it stands for and where that comes from (#668).
    private func inheritedLabel(_ field: HostSettingKey.AgentDefaultField) -> String {
        let provider = project.defaultProvider ?? .claude
        let info = host.store.settingsProvider(for: provider)
        let catalog = host.store.modelCatalog(for: provider)
        return AgentDefaultsPresentation.projectDefaultLabel(
            field, provider: provider, providerInfo: info, hostSettings: host.store.hostSettings, catalog: catalog,
            choices: AgentDefaultsPresentation.Choices(provider: info, catalog: catalog, current: AgentSettings()))
    }

    private var currentSelection: ProviderAccountChoice { ProviderAccountChoices.selection(of: project) }

    private var accountGroups: [ProviderAccountGroup] {
        ProviderAccountChoices.groups(
            providers: host.store.providers, accounts: host.store.accounts, globalDefaults: host.store.defaultAccountIDs,
            offersInherit: true, selection: currentSelection)
    }

    private var defaultSelection: Binding<ProviderAccountChoice> {
        Binding(
            get: { currentSelection },
            set: { [scene, store = host.store, id = project.id] choice in
                let params = ProviderAccountChoices.projectDefaultParams(choice, projectID: id)
                perform(scene) { try await store.setProjectDefault(id, provider: params.provider, accountID: params.accountID) }
            }
        )
    }

    /// A picker row with its scope column and, for an override, the "Overrides Shared" line under it.
    @ViewBuilder
    private func scoped(_ title: LocalizedStringKey, key: ProjectSettingKey, @ViewBuilder picker: () -> some View) -> some View {
        let scope = SettingScope(settings: project.settings, key: key)
        let action = scopeAction(scope, project: project.id, scene: scene, store: host.store)
        LabeledContent(title) {
            HStack(spacing: Spacing.m) {
                picker().labelsHidden().fixedSize()
                ScopeAccessory(scope: scope, perform: action)
            }
        }
        OverrideLine(scope: scope, perform: action)
    }

    /// A picker edits the User scope (`SettingWrite.pick`: Default, or Shared's value, removes the User value).
    private func selection(_ key: ProjectSettingKey, _ value: String?) -> Binding<String?> {
        Binding(
            get: { value },
            set: { [scene, store = host.store, project] picked in
                pick(picked.map { .string($0) }, key: key, project: project, scene: scene, store: store)
            }
        )
    }
}

/// The repo's committed commands: whether they are trusted, with Review… and Revoke.
private struct CommandsSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let trust = host.trust
        Section {
            LabeledContent("Status") {
                HStack(spacing: Spacing.m) {
                    ChangingValue(text: SettingsModel.trustLabel(trust.status(for: project.id)?.state), id: "settings-trust-status")
                    HostScopeCell(id: "settings-scope-trust")
                }
            }
            if trust.needsReview(project.id), let status = trust.status(for: project.id) {
                Button("Review…") { scene.trustReview = SceneModel.TrustReview(status: status) }
                    .accessibilityIdentifier("settings-trust-review")
                    .transition(.opacity)
            }
            if trust.isTrusted(project.id) {
                Button("Revoke", role: .destructive) {
                    perform(scene) { [id = project.id] in try await trust.revoke(id) }
                }
                .accessibilityIdentifier("settings-trust-revoke")
                .transition(.opacity)
            }
        } header: {
            Text("Commands")
        } footer: {
            Text(verbatim: SettingsModel.trustFootnote(trust.status(for: project.id)?.state))
        }
    }
}

/// Last section: removes the project from Percolator (asks first, `RootView`'s dialog); the folder stays.
private struct RemoveProjectSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        Section {
            Button("Remove Project…", role: .destructive) {
                scene.confirmingRemoveProject = RemoveProjectConfirmation(
                    project: project, sessions: host.store.sessions, queue: host.store.mergeQueue(of: project.id))
            }
            .accessibilityIdentifier("settings-remove-project")
        } footer: {
            Text("The folder stays on disk.")
        }
    }
}
