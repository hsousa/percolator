import PercolatorProtocol
import SwiftUI

enum ApprovalSummary {
    static func text(for request: PermissionRequest) -> String {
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
        return String(text.prefix(displayLimit)) + "\n" + String(localized: "… (the rest is too long to show)", bundle: #bundle)
    }

    /// The card's display text, built once per request (#639): its body re-evaluates on every surface pass, and an
    /// unknown tool's summary is a JSON encoding. Compared by value, not id: ids repeat (Codex's counter restarts with its
    /// app-server) and the card's identity is the id.
    @MainActor final class Memo {
        private var last: (request: PermissionRequest, text: String)?
        /// Builds performed; the test seam for "once per request".
        private(set) var builds = 0

        func display(for request: PermissionRequest) -> String {
            if let last, last.request == request { return last.text }
            builds += 1
            let text = ApprovalSummary.display(ApprovalSummary.text(for: request))
            last = (request, text)
            return text
        }
    }
}
