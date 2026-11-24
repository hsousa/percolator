import PercolatorProtocol
import SwiftUI

/// An agent's request for a child session (#699, ADR 0012): who asks, where the child would work, what it would be told,
/// then Allow / Deny. Full width between hairlines like the other pending
/// cards; text never truncates, the prompt scrolls past `PendingRequestLayout.approvalMaxHeight(bodyMaxHeight:)`. Ids:
/// `spawn-approval`, `spawn-approval-allow|deny`.
public struct SpawnApprovalCard: View {
    let model: SpawnApprovalModel
    var bodyMaxHeight: Double?

    public init(model: SpawnApprovalModel, bodyMaxHeight: Double? = nil) {
        self.model = model
        self.bodyMaxHeight = bodyMaxHeight
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: Spacing.m) {
                Label {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(model.title).font(.headline)
                        if let host = model.hostLine { Text(host).font(.caption).foregroundStyle(.secondary) }
                    }
                } icon: {
                    Image(systemName: "plus.rectangle.on.rectangle").foregroundStyle(.statusWaiting)
                }
                CappedScroll(maxHeight: PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: bodyMaxHeight)) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(model.request.workspace).font(.callout).foregroundStyle(.secondary)
                        Text(model.request.promptExcerpt).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.notThePerson {
                    Text(SpawnApprovalModel.notThePersonLine).font(.callout).foregroundStyle(.statusError)
                } else if model.answerFailed {
                    Text("Couldn't send your answer. Try again.", bundle: .module).font(.callout).foregroundStyle(.statusError)
                }
                HStack(spacing: Spacing.m) {
                    Button { Task { await model.answer(.deny) } } label: { Text("Deny", bundle: .module) }
                        .accessibilityIdentifier("spawn-approval-deny")
                    Spacer(minLength: 0)
                    Button { Task { await model.answer(.allow) } } label: { Text("Allow", bundle: .module) }
                        .accessibilityIdentifier("spawn-approval-allow")
                }
                .disabled(!model.canAct)
            }
            .padding(.vertical, Spacing.l)
            Divider()
        }
        .task {
            try? await Task.sleep(for: SpawnApprovalModel.armDelay)
            model.arm()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("spawn-approval")
    }
}
