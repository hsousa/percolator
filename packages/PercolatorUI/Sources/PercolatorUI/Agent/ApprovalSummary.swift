import PercolatorProtocol
import SwiftUI

enum ApprovalSummary {
    static func text(for request: PermissionRequest) -> String {
        if let percolator = PercolatorApproval(request) { return percolator.body }
        let input = request.input
        switch request.toolName {
        case "Bash": return input["command"]?.stringValue ?? "Bash"
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit":
            return "\(request.toolName) \(input["file_path"]?.stringValue ?? "")"
        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let json = (try? encoder.encode(input)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return "\(request.toolName) \(json)"
        }
    }

    /// Most characters the card lays out: it re-lays its text on every surface layout.
    static let displayLimit = 10000

    static func display(_ text: String) -> String {
        // UTF-8 count is O(1) for native strings and never below the character count: only long text pays for `count`.
        guard text.utf8.count > displayLimit, text.count > displayLimit else { return text }
        return String(text.prefix(displayLimit)) + "\n" + tooLong
    }

    private static var tooLong: String { String(localized: "… (the rest is too long to show)", bundle: #bundle) }

    /// `display` for a percolator card's lines: the same cap over all of them, an empty line counting as one character.
    static func display(_ lines: [PercolatorApproval.Line]) -> [PercolatorApproval.Line] {
        var left = displayLimit
        var shown: [PercolatorApproval.Line] = []
        for var line in lines {
            let count = max(1, (line.label?.count ?? 0) + line.value.count)
            guard count <= left else {
                line.value = String(line.value.prefix(max(0, left - (line.label?.count ?? 0))))
                return shown + [line, PercolatorApproval.Line(value: tooLong)]
            }
            left -= count
            shown.append(line)
        }
        return shown
    }

    /// The card's content, built once per request (#639): its body re-evaluates on every surface pass, and a tool's
    /// summary is an encoding or a walk of its input. Compared by value, not id: ids repeat (Codex's counter restarts with
    /// its app-server) and the card's identity is the id.
    @MainActor final class Memo {
        private var last: (request: PermissionRequest, content: PendingApprovalContent)?
        /// Builds performed; the test seam for "once per request".
        private(set) var builds = 0

        func content(for request: PermissionRequest) -> PendingApprovalContent {
            if let last, last.request == request { return last.content }
            builds += 1
            let content = PendingApprovalContent.tool(request, summary: ApprovalSummary.display(ApprovalSummary.text(for: request)))
            last = (request, content)
            return content
        }

        /// The card's display text.
        func display(for request: PermissionRequest) -> String { content(for: request).body }
    }
}
