import Foundation
import PercolatorProtocol

/// The Rename Session step's rules (#209, #867), pure. It diffs against the name and branch the session had when the step
/// opened and never re-reads the session: if the daemon's namer renames it meanwhile, what is sent is what the person
/// typed against what they saw (the daemon applies a manual rename over the namer's).
public struct RenameSessionModel: Equatable, Sendable {
    public let sessionID: SessionID
    private let initialName: String
    private let initialBranch: String?
    public var name: String {
        didSet { if name != oldValue { errorMessage = nil } }
    }
    public var branch: String {
        didSet { if branch != oldValue { errorMessage = nil } }
    }
    public private(set) var isSaving = false
    public private(set) var errorMessage: String?

    public init(session: Session) {
        sessionID = session.id
        initialName = session.name
        name = session.name
        if case let .worktree(_, branch?, _, _) = session.workspace {
            initialBranch = branch
            self.branch = branch
        } else {
            initialBranch = nil
            branch = ""
        }
    }

    /// An archived session has nothing to rename; the daemon refuses one whose workspace is missing and a project's
    /// workspace (its name is the project's).
    public static func canRename(_ session: Session) -> Bool {
        session.status != .archived && session.status != .missing && !session.isProjectWorkspace
    }

    /// Only a worktree session on a branch (a root or detached one has none to rename).
    public var hasBranchField: Bool { initialBranch != nil }

    /// Why the typed branch can't be used (an empty one included: a branch can't be cleared), nil without a branch field.
    public var branchProblem: String? {
        guard hasBranchField else { return nil }
        // The branch it already has is never a problem (it may predate or bend the rules); only an edit is checked.
        if branch.trimmingCharacters(in: .whitespacesAndNewlines) == initialBranch { return nil }
        return BranchNameRules.violation(branch.trimmingCharacters(in: .whitespacesAndNewlines))?.description
    }

    /// The changed fields, trimmed; nil when nothing changed or what is typed is unusable (blank name, bad branch).
    public var params: SessionRenameParams? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, branchProblem == nil else { return nil }
        let newName = trimmedName == initialName ? nil : trimmedName
        let trimmedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let newBranch = hasBranchField && trimmedBranch != initialBranch ? trimmedBranch : nil
        guard newName != nil || newBranch != nil else { return nil }
        return SessionRenameParams(sessionID: sessionID, name: newName, branch: newBranch)
    }

    public var canSave: Bool { params != nil && !isSaving }

    /// Starts a save: the params to send, or nil when there is nothing usable to send.
    public mutating func beginSave() -> SessionRenameParams? {
        guard canSave, let params else { return nil }
        isSaving = true
        errorMessage = nil
        return params
    }

    /// A failed save keeps the step open with the error and Rename enabled again.
    public mutating func fail(_ error: any Error) {
        isSaving = false
        errorMessage = (error as? ProtocolError).flatMap(Self.errorText(for:)) ?? ErrorMessage.text(for: error)
    }

    /// Inline text for the refusals the person can fix in the step; nil falls back to `ErrorMessage` (which keeps the
    /// daemon's detail, so `invalidRequest` and the rest are not mapped here).
    public static func errorText(for error: ProtocolError) -> String? {
        switch error.code {
        case .branchExists: String(localized: "A branch with that name already exists.", bundle: #bundle)
        case .invalidBranchName:
            error.message.isEmpty ? String(localized: "That isn't a valid branch name.", bundle: #bundle) : error.message
        default: nil
        }
    }
}
