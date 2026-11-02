import Foundation
import PercolatorProtocol

/// What a project's Home tab shows: the project's details and its archived sessions (the history a person restores
/// from). Pure, from the store's values. Read-only: editing stays in Settings.
public struct HomeModel: Equatable, Sendable {
    public struct Detail: Equatable, Sendable {
        /// Which detail this is: stable across languages (accessibility ids are built from it, never `label`).
        public enum Key: String, Equatable, Sendable { case path, branch, account, trust }
        public let key: Key
        public let label: String
        public let value: String
    }

    public struct HistoryRow: Equatable, Sendable, Identifiable {
        public let id: SessionID
        public let name: String
        /// The worktree's branch; nil for a root session or a detached HEAD.
        public let branch: String?
        public let lastActivityAt: Date
    }

    /// The project's name.
    public let title: String
    /// Path, Branch, Account, Trust, in that order; Branch only when the home has one (no tint: the Home tab doesn't show it).
    public let details: [Detail]
    /// The project's archived sessions, most recent activity first (then id), the home excluded.
    public let history: [HistoryRow]

    /// `accountName` names an account reference (`AccountDisplay.label`). `trust` is the project's repo-commands
    /// state (`TrustCenter.status(for:)`); nil reads as no commands. The details follow the home session (its folder,
    /// branch, account pin); without a live-or-archived home of this project, the project's folder and default account.
    public init(project: Project, sessions: [Session], accountName: (AccountID?) -> String, trust: TrustState? = nil) {
        title = project.name
        let mine = sessions.filter { $0.projectID == project.id }
        let home = project.homeSessionID.flatMap { id in mine.first { $0.id == id } }
        let settings = home.map { SettingsModel(session: $0, project: project) }
        let account: AccountID? = if let home { home.accountID } else { project.defaultAccountID }
        var details = [Detail(key: .path, label: String(localized: "Path"), value: settings?.workspacePath ?? project.path)]
        if let branch = settings?.branch {
            details.append(Detail(key: .branch, label: String(localized: "Branch"), value: branch))
        }
        details.append(Detail(key: .account, label: String(localized: "Account"), value: accountName(account)))
        details.append(Detail(key: .trust, label: String(localized: "Trust"), value: SettingsModel.trustLabel(trust)))
        self.details = details
        history = mine
            .filter { $0.status == .archived && $0.id != project.homeSessionID }
            .sorted { lhs, rhs in
                lhs.lastActivityAt != rhs.lastActivityAt ? lhs.lastActivityAt > rhs.lastActivityAt : lhs.id.description < rhs.id.description
            }
            .map { session in
                HistoryRow(
                    id: session.id, name: session.name, branch: SettingsModel.branch(of: session), lastActivityAt: session.lastActivityAt
                )
            }
    }
}
