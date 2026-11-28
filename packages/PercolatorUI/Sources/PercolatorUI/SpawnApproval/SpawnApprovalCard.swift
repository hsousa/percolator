import PercolatorProtocol
import SwiftUI

/// A session's spawn plan waiting for the person (#1069, ADR 0032): how many sessions, the agent's summary marked as its
/// claim, one row per session, parallel or one at a time, then Deny / Allow N. Full width between hairlines like the other
/// pending cards; text never truncates, the list scrolls past `PendingRequestLayout.approvalMaxHeight(bodyMaxHeight:)` and
/// collapses after `SpawnApprovalModel.collapsedItems`. Ids: `spawn-approval`, `spawn-approval-allow|deny|show-all`.
public struct SpawnApprovalCard: View {
    @Bindable var model: SpawnApprovalModel
    var bodyMaxHeight: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                        Text(model.askerLine).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "plus.rectangle.on.rectangle").foregroundStyle(.statusWaiting)
                }
                CappedScroll(maxHeight: PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: bodyMaxHeight)) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        if let summary = model.summaryLine { Text(summary).font(.callout).foregroundStyle(.secondary) }
                        if let mode = model.modeLine { Text(mode).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                        ForEach(model.visibleItems) { item in itemRow(item).transition(.opacity) }
                        if model.hiddenCount > 0 {
                            Button { withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.isExpanded = true } } label: {
                                Text("Show all \(model.items.count)", bundle: .module)
                            }
                            .linkButtonStyle()
                            .accessibilityIdentifier("spawn-approval-show-all")
                        }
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
                    Button { Task { await model.answer(.allow) } } label: { Text(model.allowTitle) }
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

    private func itemRow(_ item: SpawnApprovalModel.Item) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Text(verbatim: "•").foregroundStyle(.secondary)
                Text(item.title).font(.callout.weight(.medium))
                if let detail = item.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            if !item.text.isEmpty {
                Text(item.text)
                    .font(item.isPrompt ? .system(.callout, design: .monospaced) : .callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, Spacing.m)
            }
        }
    }
}
