import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Settings tab: the session's page and, in the project's home only, the project's (`SettingsModel.pages`), picked
/// with the `settings-scope` control. Every change goes to the daemon and shows when its event or answer comes back; a
/// refusal shows in the window's alert.
struct SettingsSurface: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let project = host.store.projects.first(where: { $0.id == session.projectID }) {
            let model = SettingsModel(session: session, project: project)
            let page = model.page(for: scene.settingsPages[session.id])
            let trust = host.trust.status(for: project.id)?.state
            let titled = model.pages.count == 1
            VStack(spacing: 0) {
                if model.pages.count > 1 {
                    // Outside the grouped `Form`, so it has no card behind it.
                    Picker("Settings", selection: pageSelection(model)) {
                        Text("Session").tag(SettingsModel.Page.session)
                        Text("Project").tag(SettingsModel.Page.project)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .accessibilityIdentifier("settings-scope")
                    .transition(.opacity)
                }
                // A grouped `Form` scrolls by itself on macOS.
                Form {
                    switch page {
                    case .session:
                        SessionSettingsSection(session: session, model: model, scene: scene, host: host, titled: titled)
                            .transition(.opacity)
                    case .project:
                        ProjectSettingsSection(project: project, scene: scene, host: host)
                            .transition(.opacity)
                    }
                }
                .formStyle(.grouped)
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: model)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: page)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: trust)
            .task(id: project.id) { await host.trust.refresh(project.id) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-surface")
        } else {
            ContentUnavailableView("No Project", systemImage: "questionmark.folder")
                .accessibilityIdentifier("settings-surface")
        }
    }

    private func pageSelection(_ model: SettingsModel) -> Binding<SettingsModel.Page> {
        Binding(get: { model.page(for: scene.settingsPages[session.id]) }, set: { scene.settingsPages[session.id] = $0 })
    }
}

/// Runs a daemon call; a refusal shows in the window's alert.
@MainActor
private func perform(_ scene: SceneModel, _ work: @escaping @MainActor () async throws -> Void) {
    Task {
        do { try await work() } catch { scene.errorMessage = UserMessage.text(for: error) }
    }
}

@MainActor
private func revealInFinder(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

/// The account picker's entries (nil is Default); a reference to a removed account shows as unavailable.
private struct AccountChoices: View {
    let accounts: [Account]
    let selection: AccountID?

    var body: some View {
        ForEach(AccountPickerModel.entries(accounts: accounts, selection: selection)) { entry in
            let title = entry.subtitle.map { "\(entry.title) (\($0))" } ?? entry.title
            if entry.isUnavailable || entry.needsReauth {
                Label(title, systemImage: "exclamationmark.triangle.fill").tag(entry.accountID)
            } else {
                Text(verbatim: title).tag(entry.accountID)
            }
        }
    }
}

/// A `LabeledContent` value that changes while shown. In a grouped `Form` on macOS a row's content shows up twice in the
/// accessibility tree, and the copy that carries the identifier keeps its first value: after a rename or a trust change
/// it still read the old text while the visible one, with no identifier, showed the new. Keyed by its text, the value
/// is a new view when the text changes, so no copy keeps the old one.
private struct ChangingValue: View {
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

// MARK: - Session

private struct SessionSettingsSection: View {
    let session: Session
    let model: SettingsModel
    let scene: SceneModel
    let host: HostScope
    /// Whether the section has its own title; the page selector already names it when there is one.
    let titled: Bool
    @State private var renaming: Session?

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    ChangingValue(text: session.name, id: "settings-session-name")
                        .textSelection(.enabled)
                    // The home is named after its project (renamed on the Project page).
                    if !model.isHome {
                        Button("Rename…") { renaming = session }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("settings-rename")
                    }
                }
            } label: {
                Text("Name")
                if model.isHome { Text("Named after the project") }
            }
            .sheet(item: $renaming) { session in
                RenameSessionSheet(session: session, host: host)
            }
            LabeledContent("Workspace", value: model.workspaceKind)
            LabeledContent("Path") {
                PathValue(path: model.workspacePath, canReveal: host.ref == .local, revealID: "settings-reveal")
            }
            if let branch = model.branch {
                LabeledContent("Branch") { Text(verbatim: branch).textSelection(.enabled) }
                    .transition(.opacity)
            }
            Picker(selection: accountSelection) {
                AccountChoices(
                    accounts: ProviderAccounts.accounts(for: ProviderAccounts.provider(of: session), in: host.store.accounts),
                    selection: session.accountID)
            } label: {
                Text("Account")
                if model.accountLocked { Text("Locked after the first prompt") }
            }
            .disabled(model.accountLocked)
            .accessibilityIdentifier("settings-session-account")
            if model.canArchive {
                Button("Archive…", role: .destructive) { scene.confirmingArchive = session }
                    .accessibilityIdentifier("settings-archive")
                    .transition(.opacity)
            }
        } header: {
            if titled { Text("Session") }
        } footer: {
            Text(model.isHome ? "This is the project's home session." : "These settings apply to this session only.")
        }
    }

    private var accountSelection: Binding<AccountID?> {
        Binding(
            get: { AccountPickerModel.tag(for: session.accountID) },
            set: { [scene, store = host.store, id = session.id] account in
                SessionAccountMenu.setAccount(account, for: id, store: store, scene: scene)
            }
        )
    }
}

// MARK: - Project (the home only)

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
        Section {
            TextField("Name", text: $name)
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
            LabeledContent("Path") {
                PathValue(path: project.path, canReveal: host.ref == .local, revealID: "settings-project-reveal")
            }
            LabeledContent("Tint") {
                TintPicker(project: project, scene: scene, host: host, alignment: .trailing)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings-tint")
            }
        } footer: {
            Text("The name and tint apply to the whole project.")
        }
        AgentDefaultsSection(project: project, scene: scene, host: host)
        CommandsSection(project: project, scene: scene, host: host)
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
                    scene.errorMessage = UserMessage.text(for: error)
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

    var body: some View {
        let defaults = project.agentDefaults
        let catalog = host.store.modelCatalog(for: project.defaultProvider)
        let info = host.store.providerInfo(for: project.defaultProvider)
        let choices = ProviderChoices(provider: info)
        let models = SettingsModel.modelChoices(choices.models(catalog: catalog), current: defaults?.model)
        let efforts = choices.efforts
        let modes = choices.defaultModes
        Section {
            ProviderAccountPicker(title: "Provider & Account", id: "settings-default-account", groups: accountGroups, selection: defaultSelection)
            Picker("Model", selection: selection(.model, defaults?.model)) {
                Text("Default").tag(String?.none)
                ForEach(models, id: \.value) { model in Text(verbatim: model.displayName).tag(String?.some(model.value)) }
            }
            .accessibilityIdentifier("settings-default-model")
            Picker("Effort", selection: selection(.effort, defaults?.effort)) {
                Text("Default").tag(String?.none)
                ForEach(SettingsModel.choices(efforts, current: defaults?.effort), id: \.self) { level in
                    Text(verbatim: StatusBarModel.effortLabel(level)).tag(String?.some(level))
                }
            }
            .accessibilityIdentifier("settings-default-effort")
            Picker("Permission Mode", selection: selection(.permissionMode, defaults?.permissionMode)) {
                Text("Default").tag(String?.none)
                ForEach(SettingsModel.choices(modes, current: defaults?.permissionMode), id: \.self) { mode in
                    Text(verbatim: choices.label(forMode: mode)).tag(String?.some(mode))
                }
            }
            .accessibilityIdentifier("settings-default-mode")
        } header: {
            Text("Agent Defaults")
        } footer: {
            Text("New sessions start with this provider and account. Default uses the host's setting, then \(ProviderDisplay.name(for: info))'s own.")
        }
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

    private func selection(_ field: SettingsModel.AgentDefaultField, _ value: String?) -> Binding<String?> {
        Binding(
            get: { value },
            set: { [scene, store = host.store, id = project.id, current = project.agentDefaults] picked in
                let settings = SettingsModel.agentDefaults(current, setting: field, to: picked)
                perform(scene) { try await store.setProjectAgentDefaults(id, settings) }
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
                ChangingValue(text: SettingsModel.trustLabel(trust.status(for: project.id)?.state), id: "settings-trust-status")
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
