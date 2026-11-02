import PercolatorProtocol
import SwiftUI

/// The two answers to a tool approval, with the ids and decisions the transcript's approval block uses.
enum ApprovalChoice: CaseIterable, Sendable {
    case allow, deny

    var accessibilityID: String {
        switch self {
        case .allow: "approval-allow"
        case .deny: "approval-deny"
        }
    }

    var decision: PermissionDecision {
        switch self {
        case .allow: .allow
        case .deny: .deny(message: nil)
        }
    }
}

/// A sidebar row's Allow / Deny for its pending approval, with "+n" when more requests wait behind it. Small, never
/// truncated (fixed size).
public struct ApprovalButtons: View {
    private let summary: PendingRequestSummary
    private let respond: (PermissionDecision) -> Void

    public init(summary: PendingRequestSummary, respond: @escaping (PermissionDecision) -> Void) {
        self.summary = summary
        self.respond = respond
    }

    /// "+n" for the requests waiting behind the first; nil when it is alone.
    nonisolated static func moreText(_ summary: PendingRequestSummary) -> String? {
        summary.count > 1 ? "+\(summary.count - 1)" : nil
    }

    func choose(_ choice: ApprovalChoice) { respond(choice.decision) }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Button { choose(.allow) } label: { Text("Allow", bundle: #bundle) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(ApprovalChoice.allow.accessibilityID)
            Button { choose(.deny) } label: { Text("Deny", bundle: #bundle) }
                .accessibilityIdentifier(ApprovalChoice.deny.accessibilityID)
            if let more = Self.moreText(summary) {
                Text(verbatim: more)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help(Text("\(summary.count - 1) more requests waiting", bundle: #bundle))
                    .accessibilityLabel(Text("\(summary.count - 1) more requests waiting", bundle: #bundle))
            }
        }
        .controlSize(.small)
        .fixedSize()
    }
}
