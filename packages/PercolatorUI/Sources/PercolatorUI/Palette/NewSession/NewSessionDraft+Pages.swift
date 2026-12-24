import Foundation
import PercolatorClient
import PercolatorProtocol

/// The New Session page and its header's list steps (#866), as palette pages: each row applies its pick to the draft and
/// goes back to the page.
public extension NewSessionDraft {
    static let pageID = "new-session"
    static let agentPageID = "new-agent"

    /// The page ⌘N (New Agent: Open…'s row) opens on.
    var page: PalettePage {
        PalettePage(id: sessionID == nil ? Self.pageID : Self.agentPageID, title: pageTitle, content: .newSession(self))
    }

    private var pageTitle: String {
        sessionID == nil ? String(localized: "New Session", bundle: #bundle) : String(localized: "New Agent", bundle: #bundle)
    }

    /// project ▾: every project on the host, the current one checked.
    var projectPage: PalettePage {
        let items = source.projects.map { project in
            PaletteItem(
                id: "new-session-project-\(project.id)", title: project.name, subtitle: project.path,
                symbol: "folder", section: "new-session-projects",
                actions: [PaletteAction(id: "choose", title: String(localized: "Choose", bundle: #bundle), effect: .apply { [weak self] in
                    self?.setProject(project.id)
                })],
                isChecked: project.id == projectID, projectMark: PaletteProjectMark(project, host: host))
        }
        return PalettePage(id: "new-session-projects", title: String(localized: "Project", bundle: #bundle), content: .list(items))
    }

    /// workspace ▾: the project default, the project folder, then (git) a new worktree from each base and each existing
    /// branch; a branch checked out elsewhere is listed with where, and can't be picked.
    var workspacePage: PalettePage {
        let project = project
        // Outside git the project default is the folder: one row.
        var choices: [(Workspace, String?, Bool)] = isGitRepository
            ? [(.projectDefault, nil, true), (.root, project?.path, true)]
            : [(.projectDefault, project?.path, true)]
        if isGitRepository {
            let bases = branches.baseChoices
            choices += (bases.isEmpty ? [nil] : bases.map(Optional.some)).map { (.newWorktree(base: $0), nil, true) }
            choices += branches.existingChoices.map { entry in
                (.existingBranch(entry.name), NewSessionRules.checkedOutText(entry, projectPath: project?.path ?? ""), entry.isSelectable)
            }
        }
        var items = choices.map { workspace, subtitle, selectable in
            PaletteItem(
                id: "new-session-workspace-\(Self.workspaceKey(workspace))",
                title: NewSessionRules.title(
                    workspace, defaultWorkspace: project?.settings?.defaultWorkspace, isGitRepository: isGitRepository),
                subtitle: subtitle, symbol: Self.symbol(workspace),
                section: "new-session-workspaces",
                actions: selectable
                    ? [PaletteAction(id: "choose", title: String(localized: "Choose", bundle: #bundle), effect: .apply { [weak self] in
                        self?.setWorkspace(workspace)
                    })]
                    : [],
                isChecked: workspace == self.workspace)
        }
        if let error = branches.error {
            items.append(PaletteItem(
                id: "new-session-workspace-branches-error", title: error, symbol: "exclamationmark.triangle", section: "new-session-workspaces",
                actions: []))
        }
        return PalettePage(id: "new-session-workspaces", title: String(localized: "Workspace", bundle: #bundle), content: .list(items))
    }

    /// ⌘K on New Session: its options, each a list step (the keyboard's way to what the header and status bar offer).
    var optionsItem: PaletteItem {
        var actions = sessionID != nil ? [] : [
            PaletteAction(id: "project", title: String(localized: "Project…", bundle: #bundle), symbol: "folder", effect: .push(projectPage)),
            PaletteAction(
                id: "workspace", title: String(localized: "Workspace…", bundle: #bundle), symbol: "arrow.triangle.branch",
                effect: .pushPage { [weak self] in self?.workspacePage }),
        ]
        if offersAccountMenu {
            actions.append(PaletteAction(
                id: "account", title: String(localized: "Provider…", bundle: #bundle), symbol: "sparkles",
                effect: .push(accountPage)))
        }
        let model = StatusBarModel(statusBarInput, now: .now)
        if model.showsModels {
            actions.append(PaletteAction(id: "model", title: String(localized: "Model…", bundle: #bundle), symbol: "cpu", effect: .push(modelPage(model))))
        }
        if model.showsEffort {
            actions.append(PaletteAction(
                id: "effort", title: String(localized: "Effort…", bundle: #bundle), symbol: "gauge.with.dots.needle.50percent",
                effect: .push(effortPage(model))))
        }
        if model.showsModes {
            actions.append(PaletteAction(id: "mode", title: String(localized: "Mode…", bundle: #bundle), symbol: "hand.raised", effect: .push(modePage(model))))
        }
        return PaletteItem(id: Self.pageID, title: pageTitle, section: Self.pageID, actions: actions)
    }

    /// Provider: one row per provider and account, led by the provider's mark and named after it (an unavailable
    /// provider's can't be picked, but the current one).
    var accountPage: PalettePage {
        let target = target
        let items = accountGroups.flatMap { group in
            group.rows.map { row in
                PaletteItem(
                    id: "new-session-account-\(row.id)", title: ProviderDisplay.name(for: group.provider),
                    subtitle: Self.accountDetail(row, in: group), section: "new-session-accounts",
                    actions: group.isSelectable(row, selection: target)
                        ? [choose { [weak self] in self?.setTarget(row.choice) }] : [],
                    providerIcon: ProviderIcon.icon(for: group.provider), isChecked: row.choice == target)
            }
        }
        return PalettePage(id: "new-session-accounts", title: String(localized: "Provider", bundle: #bundle), content: .list(items))
    }

    /// Which account a provider row is: its name (only when the provider has several), then its email or sign-in state.
    private static func accountDetail(_ row: ProviderAccountGroup.Row, in group: ProviderAccountGroup) -> String? {
        let name = group.rows.count > 1 ? row.title : nil
        let state = row.caption ?? (row.needsReauth ? String(localized: "Signed out", bundle: #bundle) : nil)
        let parts = [name, state].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func modelPage(_ model: StatusBarModel) -> PalettePage {
        let items = model.models.map { entry in
            PaletteItem(
                id: "new-session-model-\(entry.value)", title: entry.displayName, subtitle: entry.description,
                section: "new-session-models",
                actions: [choose { [weak self] in self?.pick(model.pickModel(entry.value)) }], isChecked: model.checkedModel == entry.value)
        }
        return PalettePage(id: "new-session-models", title: String(localized: "Model", bundle: #bundle), content: .list(items))
    }

    private func effortPage(_ model: StatusBarModel) -> PalettePage {
        let items = model.effortLevels.map { level in
            PaletteItem(
                id: "new-session-effort-\(level)", title: StatusBarModel.effortLabel(level),
                section: "new-session-efforts",
                actions: [choose { [weak self] in self?.pick(model.pickEffort(level)) }], isChecked: model.checkedEffort == level)
        }
        return PalettePage(id: "new-session-efforts", title: String(localized: "Effort", bundle: #bundle), content: .list(items))
    }

    private func modePage(_ model: StatusBarModel) -> PalettePage {
        let items = model.modes.map { mode in
            PaletteItem(
                id: "new-session-mode-\(mode)", title: model.label(forMode: mode),
                section: "new-session-modes",
                actions: [choose { [weak self] in self?.pick(model.pickMode(mode)) }], isChecked: model.checkedMode == mode)
        }
        return PalettePage(id: "new-session-modes", title: String(localized: "Mode", bundle: #bundle), content: .list(items))
    }

    private func choose(_ apply: @escaping @MainActor @Sendable () -> Void) -> PaletteAction {
        PaletteAction(id: "choose", title: String(localized: "Choose", bundle: #bundle), effect: .apply(apply))
    }

    /// The header's workspace ▾ title.
    var workspaceTitle: String {
        NewSessionRules.title(workspace, defaultWorkspace: project?.settings?.defaultWorkspace, isGitRepository: isGitRepository)
    }

    private static func workspaceKey(_ workspace: Workspace) -> String {
        switch workspace {
        case .projectDefault: "default"
        case .root: "root"
        case .newWorktree(let base): "worktree-\(base ?? "")"
        case .existingBranch(let name): "branch-\(name)"
        }
    }

    private static func symbol(_ workspace: Workspace) -> String {
        switch workspace {
        case .projectDefault: "gearshape"
        case .root: "folder"
        case .newWorktree: "plus.square.on.square"
        case .existingBranch: "arrow.triangle.branch"
        }
    }
}
