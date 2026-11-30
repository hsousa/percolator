import Foundation
import PercolatorClient
import PercolatorProtocol

/// What an approval-style pending card says (#941): a tool approval, a spawn approval or a held message, all on the
/// #939 chrome. Pure: the view only draws it.
struct PendingApprovalContent: Equatable {
    enum Kind: Equatable { case tool, spawn, held }

    var kind: Kind
    var eyebrow = ""
    var question = ""
    /// A line under the question (a spawn plan's summary and mode).
    var meta: String?
    /// The tool's description / the held message's reason.
    var secondary: String?
    /// The request itself: monospace for a tool, quoted for a spawn plan's sessions or a held message.
    var body = ""
    /// A percolator tool's request (#950), drawn line by line instead of `body`.
    var lines: [PercolatorApproval.Line]?
    /// A closing line under the request (what a spawn plan's Allow covers).
    var footnote: String?
    var denyTitle = ""
    var allowTitle = ""

    var cardID = ""
    var allowID = ""
    var denyID = ""

    static func tool(_ request: PermissionRequest, summary: String) -> Self {
        let percolator = PercolatorApproval(request)
        let generic: String = switch request.toolName {
        case "Bash": String(localized: "Allow this command?", bundle: #bundle)
        case "Edit", "MultiEdit", "NotebookEdit": String(localized: "Allow this edit?", bundle: #bundle)
        case "Write": String(localized: "Allow this write?", bundle: #bundle)
        case "Read": String(localized: "Allow this read?", bundle: #bundle)
        default: String(localized: "Allow this tool call?", bundle: #bundle)
        }
        return Self(
            kind: .tool, eyebrow: percolator?.name ?? request.toolName, question: percolator?.question ?? generic, secondary: request.description, body: summary,
            lines: percolator.map { ApprovalSummary.display($0.lines) },
            denyTitle: String(localized: "Deny", bundle: #bundle), allowTitle: String(localized: "Allow", bundle: #bundle),
            cardID: "approval-card", allowID: "approval-allow", denyID: "approval-deny"
        )
    }

    /// A spawn plan (#1069, ADR 0032): every planned session listed (the scroll caps the height), the summary as the agent's claim.
    @MainActor static func spawn(_ model: SpawnApprovalModel) -> Self {
        let meta = [model.summaryLine, model.modeLine].compactMap { $0 }
        let body = model.items.map { item in
            var line = "• \(item.title)"
            if let detail = item.detail { line += " (\(detail))" }
            if !item.text.isEmpty { line += "\n   \(item.text)" }
            return line
        }.joined(separator: "\n")
        let count = model.items.count
        let footnote = count == 1
            ? String(localized: "Allow starts this session only; anything else the agent wants asks you again.", bundle: #bundle)
            : String(localized: "Allow covers exactly these \(count) sessions; anything else the agent wants asks you again.", bundle: #bundle)
        return Self(
            kind: .spawn, eyebrow: String(localized: "New sessions · from “\(model.pending.sessionName)”", bundle: #bundle),
            question: model.title, meta: meta.isEmpty ? nil : meta.joined(separator: " · "), body: body,
            footnote: footnote, denyTitle: String(localized: "Deny", bundle: #bundle), allowTitle: model.allowTitle,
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
