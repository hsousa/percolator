import Foundation
import PercolatorProtocol

/// What the Diff tab shows (#1154): the session's live diff in one scope, or one of its commits.
public enum DiffScopeChoice: Hashable, Sendable {
    /// Since the session started: committed and uncommitted work.
    case session
    /// The work tree against `HEAD`.
    case uncommitted
    /// One commit of the session's list, against its first parent.
    case commit(String)

    /// The reads that back it.
    public var target: DiffTarget {
        switch self {
        case .session: .live(.session)
        case .uncommitted: .live(.uncommitted)
        case .commit(let sha): .commit(sha)
        }
    }
}

/// The Diff tab's scope menu (#1154): Session, Uncommitted, then one item per commit, newest first. Pure.
public enum DiffScopeMenuModel {
    public struct Item: Equatable, Identifiable, Sendable {
        public let choice: DiffScopeChoice
        public let title: String
        /// The first commit: a divider goes before it.
        public let startsCommits: Bool

        public var id: DiffScopeChoice { choice }
    }

    /// `offersSession`: `DiffReviewState.offersSession`.
    public static func items(commits: [DiffCommit], truncated: Bool, offersSession: Bool = true) -> [Item] {
        let live: [DiffScopeChoice] = offersSession ? [.session, .uncommitted] : [.uncommitted]
        return live.map { Item(choice: $0, title: title(for: $0, commits: commits), startsCommits: false) } + commits.enumerated().map { index, commit in
            Item(choice: .commit(commit.sha), title: commitTitle(commit.sha, subject: commit.subject), startsCommits: index == 0)
        }
    }

    /// The menu button's label: the choice's own title (a commit no longer listed shows its short id).
    public static func title(for choice: DiffScopeChoice, commits: [DiffCommit]) -> String {
        switch choice {
        case .session: String(localized: "Session", bundle: #bundle)
        case .uncommitted: String(localized: "Uncommitted", bundle: #bundle)
        case .commit(let sha): commitTitle(sha, subject: commits.first { $0.sha == sha }?.subject ?? "")
        }
    }

    /// Shown under the commits when the daemon listed only the newest.
    public static func truncationNote(truncated: Bool) -> String? {
        truncated ? String(localized: "Only the newest \(DiffCommit.maxListed) commits are listed", bundle: #bundle) : nil
    }

    /// `abc1234 Subject`; the short id alone without a subject.
    static func commitTitle(_ sha: String, subject: String) -> String {
        let short = String(sha.prefix(7))
        return subject.isEmpty ? short : "\(short) \(subject)"
    }

    /// The accessibility id of a menu item.
    public static func identifier(for choice: DiffScopeChoice) -> String {
        switch choice {
        case .session: "diff-scope-session"
        case .uncommitted: "diff-scope-uncommitted"
        case .commit(let sha): "diff-scope-commit-\(sha.prefix(7))"
        }
    }
}
