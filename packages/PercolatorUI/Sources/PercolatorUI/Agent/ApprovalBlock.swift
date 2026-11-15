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

/// "Waiting on you": full width between hairlines, orange symbol, the request in monospace, Allow / Deny. Description and
/// request are shown in full, scrolling together past `PendingRequestLayout.approvalMaxHeight` (#583); the buttons stay put.
struct ApprovalBlock: View {
    let request: PermissionRequest
    let isResponding: Bool
    let bindsShortcuts: Bool
    var bodyMaxHeight: Double?
    let respond: (PermissionDecision) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var summary = ApprovalSummary.Memo()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: Spacing.l) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting).font(.title3)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                    .accessibilityLabel(Text("Waiting on you", bundle: .module))
                VStack(alignment: .leading, spacing: Spacing.s) {
                    CappedScroll(maxHeight: PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: bodyMaxHeight)) {
                        VStack(alignment: .leading, spacing: Spacing.s) {
                            Group {
                                if let description = request.description {
                                    Text(verbatim: description).textSelection(.enabled)
                                } else {
                                    Text("Allow this tool call?", bundle: .module)
                                }
                            }
                            .font(.headline)
                            Text(verbatim: summary.display(for: request)).font(.callout.monospaced())
                                .textSelection(.enabled)
                                .accessibilityIdentifier("approval-command")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Button { respond(.allow) } label: { Text("Allow", bundle: .module) }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(bindsShortcuts ? KeyboardShortcut(.return, modifiers: []) : nil)
                            .accessibilityIdentifier("approval-allow")
                        Button { respond(.deny(message: nil)) } label: { Text("Deny", bundle: .module) }
                            .keyboardShortcut(bindsShortcuts ? KeyboardShortcut(.delete, modifiers: .command) : nil)
                            .accessibilityIdentifier("approval-deny")
                    }
                    .disabled(isResponding)
                }
            }
            .padding(.vertical, Spacing.l)
            Divider()
        }
        .accessibilityElement(children: .contain)
    }
}
