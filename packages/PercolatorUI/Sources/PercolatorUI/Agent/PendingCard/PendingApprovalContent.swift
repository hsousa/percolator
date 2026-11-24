import Foundation
import PercolatorProtocol

/// What an approval-style pending card says (#941): a tool approval, a spawn approval or a held message, all on the
/// #939 chrome. Pure: the view only draws it.
struct PendingApprovalContent: Equatable {
    enum Kind: Equatable { case tool, spawn, held }

    var kind: Kind
    var eyebrow = ""
    var question = ""
    /// A line under the question (a spawn's workspace).
    var meta: String?
    /// The tool's description / the held message's reason.
    var secondary: String?
    /// The request itself: monospace for a tool, quoted for a spawn prompt or a held message.
    var body = ""
    var budgetLine: String?
    var denyTitle = ""
    var allowTitle = ""

    var cardID = ""
    var allowID = ""
    var denyID = ""

    static func tool(_ request: PermissionRequest, summary: String) -> Self {
        let question: String = switch request.toolName {
        case "Bash": String(localized: "Allow this command?", bundle: #bundle)
        case "Edit", "MultiEdit", "NotebookEdit": String(localized: "Allow this edit?", bundle: #bundle)
        case "Write": String(localized: "Allow this write?", bundle: #bundle)
        case "Read": String(localized: "Allow this read?", bundle: #bundle)
        default: String(localized: "Allow this tool call?", bundle: #bundle)
        }
        return Self(
            kind: .tool, eyebrow: request.toolName, question: question, secondary: request.description, body: summary,
            denyTitle: String(localized: "Deny", bundle: #bundle), allowTitle: String(localized: "Allow", bundle: #bundle),
            cardID: "approval-card", allowID: "approval-allow", denyID: "approval-deny"
        )
    }

    static func spawn(_ request: SpawnApprovalRequest, budget: Int) -> Self {
        let name = request.sessionName
        let line = budget == 1
            ? String(localized: "Allow lets “\(name)” start 1 session without asking again. You can revoke it in the session's settings.", bundle: #bundle)
            : String(localized: "Allow lets “\(name)” start up to \(budget) sessions without asking again. You can revoke it in the session's settings.", bundle: #bundle)
        return Self(
            kind: .spawn, eyebrow: String(localized: "New session · from “\(name)”", bundle: #bundle),
            question: String(localized: "Start a new session?", bundle: #bundle), meta: request.workspace, body: request.promptExcerpt,
            budgetLine: line, denyTitle: String(localized: "Deny", bundle: #bundle), allowTitle: String(localized: "Allow", bundle: #bundle),
            cardID: "spawn-approval", allowID: "spawn-approval-allow", denyID: "spawn-approval-deny"
        )
    }

    static func held(_ message: HeldSessionMessage) -> Self {
        Self(
            kind: .held, eyebrow: String(localized: "Held message", bundle: #bundle),
            question: String(localized: "“\(message.fromName)” → “\(message.toName)”: release this message?", bundle: #bundle),
            secondary: message.reason, body: message.excerpt,
            denyTitle: String(localized: "Drop", bundle: #bundle), allowTitle: String(localized: "Release", bundle: #bundle),
            cardID: "held-message", allowID: "held-message-release", denyID: "held-message-drop"
        )
    }
}
