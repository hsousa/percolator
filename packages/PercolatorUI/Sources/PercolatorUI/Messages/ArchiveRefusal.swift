import Foundation
import PercolatorProtocol

/// The daemon's refusal to archive a session without `force` (#656, #749): the alert asking whether to archive anyway,
/// worded for what would be lost. Any other error is not a refusal to ask about (nil).
public struct ArchiveRefusal: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// `workspaceDirty`: the worktree has uncommitted changes.
        case uncommittedChanges
        /// `branchUnmerged`: the branch Percolator made has commits merged nowhere it looks (only when a client asks for
        /// a legacy worktree's removal; the apps no longer do).
        case unmergedBranch
    }

    public let reason: Reason
    public let title: String
    public let message: String

    /// The forcing button's title.
    public var confirmLabel: String {
        switch reason {
        case .uncommittedChanges: String(localized: "Discard Changes and Archive", bundle: #bundle)
        case .unmergedBranch: String(localized: "Archive Anyway", bundle: #bundle)
        }
    }

    public init?(_ error: any Error, session: Session) {
        guard let error = error as? ProtocolError else { return nil }
        switch error.code {
        case .workspaceDirty: self.init(.uncommittedChanges, session: session)
        case .branchUnmerged: self.init(.unmergedBranch, session: session)
        default: return nil
        }
    }

    public init(_ reason: Reason, session: Session) {
        self.reason = reason
        switch reason {
        case .uncommittedChanges:
            title = String(localized: "The worktree has uncommitted changes", bundle: #bundle)
            message = String(localized: "Archiving \(session.name) would discard them.", bundle: #bundle)
        case .unmergedBranch:
            title = String(localized: "The branch has commits that aren't merged", bundle: #bundle)
            // Forcing also discards whatever is uncommitted: the daemon reports the branch first and checks no further.
            if case let .worktree(_, branch?, _, _) = session.workspace {
                message = String(
                    localized: "Archiving \(session.name) would delete its branch \(branch), those commits and any uncommitted changes.",
                    bundle: #bundle
                )
            } else {
                message = String(
                    localized: "Archiving \(session.name) would delete its branch, those commits and any uncommitted changes.",
                    bundle: #bundle
                )
            }
        }
    }
}
