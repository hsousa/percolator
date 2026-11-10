import PercolatorProtocol
import PercolatorUI

/// The Rename Session sheet's rules (#209), pure. It diffs against the name and branch the session had when the sheet
/// opened and never re-reads the session: if the daemon's namer renames it meanwhile, what is sent is what the person
/// typed against what they saw (the daemon applies a manual rename over the namer's).
struct RenameSessionModel: Equatable {
    let sessionID: SessionID
    private let initialName: String
    private let initialBranch: String?
    var name: String {
        didSet { if name != oldValue { errorMessage = nil } }
    }
    var branch: String {
        didSet { if branch != oldValue { errorMessage = nil } }
    }
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    init(session: Session) {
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

    /// An archived session has nothing to rename, and the daemon refuses one whose workspace is missing.
    static func canRename(_ session: Session) -> Bool { session.status != .archived && session.status != .missing }

    /// Only a worktree session on a branch (a root or detached one has none to rename).
    var hasBranchField: Bool { initialBranch != nil }

    /// Why the typed branch can't be used (an empty one included: a branch can't be cleared), nil without a branch field.
    var branchProblem: String? {
        guard hasBranchField else { return nil }
        // The branch it already has is never a problem (it may predate or bend the rules); only an edit is checked.
        if branch.trimmingCharacters(in: .whitespacesAndNewlines) == initialBranch { return nil }
        return BranchNameRules.violation(branch.trimmingCharacters(in: .whitespacesAndNewlines))?.description
    }

    /// The changed fields, trimmed; nil when nothing changed or what is typed is unusable (blank name, bad branch).
    var params: SessionRenameParams? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, branchProblem == nil else { return nil }
        let newName = trimmedName == initialName ? nil : trimmedName
        let trimmedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let newBranch = hasBranchField && trimmedBranch != initialBranch ? trimmedBranch : nil
        guard newName != nil || newBranch != nil else { return nil }
        return SessionRenameParams(sessionID: sessionID, name: newName, branch: newBranch)
    }

    var canSave: Bool { params != nil && !isSaving }

    /// Starts a save: the params to send, or nil when Save is disabled (so a second ⌘↩ while saving is a no-op).
    mutating func beginSave() -> SessionRenameParams? {
        guard canSave, let params else { return nil }
        isSaving = true
        errorMessage = nil
        return params
    }

    /// A failed save keeps the sheet open with the error and Save enabled again.
    mutating func fail(_ error: any Error) {
        isSaving = false
        errorMessage = (error as? ProtocolError).flatMap(Self.errorText(for:)) ?? ErrorMessage.text(for: error)
    }

    /// Inline text for the refusals the person can fix in the sheet; nil falls back to `ErrorMessage` (which keeps the
    /// daemon's detail, so `invalidRequest` and the rest are not mapped here).
    static func errorText(for error: ProtocolError) -> String? {
        switch error.code {
        case .branchExists: String(localized: "A branch with that name already exists.")
        case .invalidBranchName:
            error.message.isEmpty ? String(localized: "That isn't a valid branch name.") : error.message
        default: nil
        }
    }
}
