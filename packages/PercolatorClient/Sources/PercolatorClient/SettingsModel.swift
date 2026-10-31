import Foundation
import PercolatorProtocol

/// What the Settings tab shows for one session: pure, from the store's values.
public struct SettingsModel: Equatable, Sendable {
    /// One of a project's agent defaults, as a Settings picker changes it.
    public enum AgentDefaultField: Sendable { case model, effort, permissionMode }

    /// A page of the Settings tab: the session's settings, or (the home only) the project's.
    public enum Page: Hashable, Sendable, CaseIterable { case session, project }

    /// The session is its project's home (`Project.homeSessionID`).
    public let isHome: Bool
    /// The pages this session's Settings tab has, in picker order: Session and Project for the home (the only session
    /// with the project's settings), just Session otherwise.
    public var pages: [Page] { isHome ? [.session, .project] : [.session] }
    /// The page the tab opens on: Project for the home, Session otherwise.
    public var defaultPage: Page { isHome ? .project : .session }

    /// The page shown for `picked` (the tab's transient choice; nil = not chosen yet): the default page until one is
    /// picked, and never a page the session doesn't have.
    public func page(for picked: Page?) -> Page {
        guard let picked, pages.contains(picked) else { return defaultPage }
        return picked
    }
    /// "Project folder" or "Worktree".
    public let workspaceKind: String
    /// The project's path for a root session, the worktree's path otherwise.
    public let workspacePath: String
    /// The worktree's branch; nil for a root session or a detached HEAD.
    public let branch: String?
    /// The account is fixed: an agent has a Claude conversation (the daemon's `accountLocked` rule).
    public let accountLocked: Bool
    /// Neither the home nor already archived.
    public let canArchive: Bool
    /// The window title: the project's name for the home, else the session's.
    public let title: String
    /// The window subtitle: "Home" for the home, else "project · branch" (just the project without a branch).
    public let subtitle: String

    public init(session: Session, project: Project) {
        let isHome = project.homeSessionID == session.id
        self.isHome = isHome
        switch session.workspace {
        case .root:
            workspaceKind = String(localized: "Project folder")
            workspacePath = project.path
            branch = nil
        case .worktree(let path, let branch, _, _):
            workspaceKind = String(localized: "Worktree")
            workspacePath = path
            self.branch = branch
        }
        accountLocked = AccountDisplay.isLocked(session)
        canArchive = !isHome && session.status != .archived
        title = isHome ? project.name : session.name
        if isHome {
            subtitle = String(localized: "Home")
        } else if let branch {
            subtitle = "\(project.name) · \(branch)"
        } else {
            subtitle = project.name
        }
    }

    /// What the project name field does when it commits.
    public enum ProjectNameCommit: Equatable, Sendable {
        /// Send this (trimmed, non-empty) name.
        case send(String)
        /// Send nothing and show the project's current name: the text is empty or is still the baseline.
        case revert
    }

    /// The outcome of committing the name field's `text`. `baseline` is the name the field was last seeded or
    /// committed with: text that still equals it was not edited, so it never overwrites a rename made elsewhere.
    public static func projectNameCommit(_ text: String, baseline: String) -> ProjectNameCommit {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == baseline ? .revert : .send(trimmed)
    }

    /// The project's agent defaults with `field` set to `value` (nil = not set) and the other fields kept: the whole
    /// value `setProjectAgentDefaults` takes (all-nil clears them).
    public static func agentDefaults(
        _ current: AgentSettings?, setting field: AgentDefaultField, to value: String?
    ) -> AgentSettings {
        var settings = current ?? AgentSettings()
        switch field {
        case .model: settings.model = value
        case .effort: settings.effort = value
        case .permissionMode: settings.permissionMode = value
        }
        return settings
    }

    /// The model picker's entries: `models`, plus the current pick when they don't list it (a full model id, or a
    /// catalog that changed), so the picker can still show it.
    public static func modelChoices(_ models: [ClaudeModel], current: String?) -> [ClaudeModel] {
        guard let current, !models.contains(where: { $0.value == current }) else { return models }
        return models + [ClaudeModel(value: current, displayName: current)]
    }

    /// A picker's values (efforts, modes), plus the current pick when they don't list it (Claude's `default` mode,
    /// say), so the picker can still show it.
    public static func choices(_ values: [String], current: String?) -> [String] {
        guard let current, !values.contains(current) else { return values }
        return values + [current]
    }

    /// What the Commands section says about its status, so an empty or untrusted one isn't a bare label.
    public static func trustFootnote(_ state: TrustState?) -> String {
        switch state {
        case .noCommands?, nil:
            String(localized: "Commands are shell commands a repo lists in its .percolator.json. This project has none.")
        case .trusted?:
            String(localized: "The repo's commands run. Revoke to stop running them until you approve them again.")
        case .untrusted?:
            String(localized: "The repo lists commands in .percolator.json. They don't run until you review and approve them.")
        case .changed?:
            String(localized: "The repo's commands changed since you approved them. They don't run until you review them again.")
        }
    }

    /// The repo commands' status line: "No commands" (also while unknown), "Trusted" or "Needs review".
    public static func trustLabel(_ state: TrustState?) -> String {
        switch state {
        case .noCommands?, nil: String(localized: "No commands")
        case .trusted?: String(localized: "Trusted")
        case .untrusted?, .changed?: String(localized: "Needs review")
        }
    }
}
