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
}

/// "Waiting on you": full width between hairlines, orange symbol, the request in monospace, Allow / Deny.
struct ApprovalBlock: View {
    let request: PermissionRequest
    let isResponding: Bool
    let bindsShortcuts: Bool
    let respond: (PermissionDecision) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: Spacing.l) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting).font(.title3)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                    .accessibilityLabel(Text("Waiting on you", bundle: .module))
                VStack(alignment: .leading, spacing: Spacing.s) {
                    if let description = request.description {
                        Text(verbatim: description).font(.headline)
                    } else {
                        Text("Allow this tool call?", bundle: .module).font(.headline)
                    }
                    Text(verbatim: ApprovalSummary.text(for: request)).font(.callout.monospaced())
                        .textSelection(.enabled).lineLimit(8)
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
