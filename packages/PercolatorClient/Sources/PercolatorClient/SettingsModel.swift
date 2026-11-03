import Foundation
import PercolatorProtocol

/// A session's facts as the window title, Home and the (project-only) Settings tab show them, plus the Settings tab's
/// pure helpers: from the store's values.
public struct SettingsModel: Equatable, Sendable {
    /// The session is its project's home (`Project.homeSessionID`): the only session whose Settings tab shows the
    /// project's settings. Any other session's (a `.settings` tab stored before Settings became project-only) shows
    /// an empty state pointing at the project's Home.
    public let isHome: Bool
    /// The project's path for a root session, the worktree's path otherwise.
    public let workspacePath: String
    /// The worktree's branch; nil for a root session or a detached HEAD.
    public let branch: String?
    /// The window title: the project's name for the home, else the session's.
    public let title: String
    /// The window subtitle: "Home" for the home, else "project · branch" (just the project without a branch).
    public let subtitle: String

    public init(session: Session, project: Project) {
        let isHome = project.homeSessionID == session.id
        self.isHome = isHome
        switch session.workspace {
        case .root: workspacePath = project.path
        case .worktree(let path, _, _, _): workspacePath = path
        }
        branch = Self.branch(of: session)
        title = isHome ? project.name : session.name
        if isHome {
            subtitle = String(localized: "Home")
        } else if let branch {
            subtitle = "\(project.name) · \(branch)"
        } else {
            subtitle = project.name
        }
    }

    /// The `isHome` rule over a host's projects: `session` is its project's home (false when the project isn't listed).
    public static func isHome(_ session: Session, in projects: [Project]) -> Bool {
        projects.first { $0.id == session.projectID }?.homeSessionID == session.id
    }

    /// A session's branch: the worktree's; nil for a root session or a detached HEAD.
    public static func branch(of session: Session) -> String? {
        switch session.workspace {
        case .root: nil
        case .worktree(_, let branch, _, _): branch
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

    /// The Settings page's read-only Icon row (#249; the picker is #133).
    public enum IconDisplay: Equatable, Sendable {
        /// An SF Symbol name.
        case symbol(String)
        /// An image in the repo: its file name.
        case image(String)
        /// No icon set anywhere.
        case none
    }

    /// The icon in effect (applied User, else applied Shared, else the global one) as the Icon row shows it.
    public static func iconDisplay(_ settings: ProjectSettings?) -> IconDisplay {
        switch (settings ?? ProjectSettings())[.icon].effective?.iconValue {
        case .symbol(let name)?: .symbol(name)
        case .image(let path)?: .image((path as NSString).lastPathComponent)
        case nil: .none
        }
    }

    /// The Project section's footer note when `.percolator.local.json` is tracked by git: User values then show up in
    /// `git status`. nil otherwise.
    public static func localFileNote(_ settings: ProjectSettings?) -> String? {
        guard settings?.localFileTracked == true else { return nil }
        return String(localized: "This repo tracks .percolator.local.json, so values you set for yourself show up in git status.")
    }

    /// A project's agent defaults as clients show them (Settings pickers, the status bar's Default): each field's applied
    /// User value, else applied Shared one (`ProjectSettings.agentDefaults`; an inherited global value is never a pick,
    /// nil = "Default"), minus a value `provider` refuses (`AgentSettings.keepingValid(for:)`,
    /// the daemon's resolution rule), so a Claude-only effort in a Codex project shows as Default. `provider` =
    /// `DaemonStore.settingsProvider(for:)` of the project's default provider (Settings) or the agent's (status bar).
    public static func agentDefaults(_ settings: ProjectSettings?, provider: ProviderInfo?) -> AgentSettings {
        (settings ?? ProjectSettings()).agentDefaults.keepingValid(for: provider)
    }

    /// The model picker's entries: `models`, plus the current pick when they don't list it (a full model id, or a
    /// catalog that changed), so the picker can still show it.
    public static func modelChoices(_ models: [ModelInfo], current: String?) -> [ModelInfo] {
        guard let current, !models.contains(where: { $0.value == current }) else { return models }
        return models + [ModelInfo(value: current, displayName: current)]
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
