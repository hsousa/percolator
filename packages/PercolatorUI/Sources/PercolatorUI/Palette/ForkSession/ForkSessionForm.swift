import Foundation
import PercolatorProtocol

/// Fork from Here was chosen on a reply (#147): what the fork step forks.
public struct ForkRequest: Identifiable, Hashable, Sendable {
    public let sessionID: SessionID
    public let agentID: AgentID
    /// The reply's provider message id (`SessionForkParams.messageID`).
    public let messageID: String
    public let projectID: ProjectID
    /// `"<source name> fork"`, the name field's starting text.
    public let defaultName: String
    public var id: String { messageID }

    /// Nil for a target without a message id (never a fork point).
    public init?(session: Session, agentID: AgentID, target: MessageTarget) {
        guard let messageID = target.messageID, !messageID.isEmpty else { return nil }
        self.sessionID = session.id
        self.agentID = agentID
        self.messageID = messageID
        self.projectID = session.projectID
        self.defaultName = String(localized: "\(session.name) fork", bundle: #bundle)
    }
}

/// The fork step's rules, pure: the workspace choice, the name, and a new worktree's branch (typed, else the daemon's
/// derived placeholder from `session.previewWorkspace`, the same derivation as New Session's), checked against
/// `BranchNameRules` and the project's existing branches; a refusal shows inline (`errorMessage`).
struct ForkSessionForm: Equatable {
    enum Choice: String, Hashable, Sendable { case same, newWorktree }

    let isGitRepository: Bool
    var choice = Choice.same
    var name: String
    var branch = ""
    /// The daemon's branch (`WorkspacePreview.branch`) and the trimmed name it was derived for (`setBranchPlaceholder`).
    private var placeholder = ""
    private var placeholderName = ""
    /// The daemon's branch for the current name; "" until it answers for that name (⌘↩ within the debounce after an
    /// edit never sends the previous name's branch).
    var branchPlaceholder: String { placeholderName == trimmedName ? placeholder : "" }
    /// The project's local branch names (`project.branches`); empty until loaded.
    var existingBranches: Set<String> = []
    var isForking = false
    /// The daemon's refusal, under the form; editing the name or branch clears it.
    var errorMessage: String?

    init(defaultName: String, isGitRepository: Bool) {
        self.name = defaultName
        self.isGitRepository = isGitRepository
    }

    mutating func setBranchPlaceholder(_ branch: String, forName name: String) {
        placeholder = branch
        placeholderName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var choices: [Choice] { isGitRepository ? [.same, .newWorktree] : [.same] }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The branch a new worktree gets: the typed one, else the placeholder; nil for the same workspace or when neither exists.
    var branchToSend: String? {
        guard choice == .newWorktree else { return nil }
        let typed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = typed.isEmpty ? branchPlaceholder : typed
        return branch.isEmpty ? nil : branch
    }

    /// Why the new worktree's branch can't be used, shown under the field.
    var branchProblem: String? {
        guard choice == .newWorktree else { return nil }
        let typed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, let violation = BranchNameRules.violation(typed) { return violation.description }
        if let branch = branchToSend, existingBranches.contains(branch) {
            return String(localized: "A branch named \(branch) already exists.", bundle: #bundle)
        }
        return nil
    }

    var workspace: ForkWorkspace? {
        switch choice {
        case .same: .same
        case .newWorktree: branchToSend.map { .newWorktree(branch: $0) }
        }
    }

    var canFork: Bool { !isForking && !trimmedName.isEmpty && branchProblem == nil && workspace != nil }

    /// What Fork sends for `request`; nil while the form can't fork.
    func params(for request: ForkRequest) -> SessionForkParams? {
        guard canFork, let workspace else { return nil }
        return SessionForkParams(
            sessionID: request.sessionID, agentID: request.agentID, messageID: request.messageID, workspace: workspace,
            name: trimmedName
        )
    }

    /// The daemon refused: the sheet stays open with the reason (`fork-error`) and Fork can be pressed again.
    /// `worktreeMissing` gets fork wording (the shared text speaks of restoring).
    mutating func failed(_ error: any Error) {
        if let error = error as? ProtocolError, error.code == .worktreeMissing {
            errorMessage = String(localized: "This session's worktree was removed, so it can't be forked.", bundle: #bundle)
        } else {
            errorMessage = ErrorMessage.text(for: error)
        }
        isForking = false
    }
}
