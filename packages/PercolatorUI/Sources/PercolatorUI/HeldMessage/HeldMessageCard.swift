import PercolatorProtocol
import SwiftUI

/// A message the hop guard holds (#701, ADR 0012): who wrote to whom, why it waits, its words, then Drop / Release. Full
/// width between hairlines like the other pending cards; text never truncates, the message scrolls past
/// `PendingRequestLayout.approvalMaxHeight(bodyMaxHeight:)`. Ids: `held-message`, `held-message-release|drop`.
public struct HeldMessageCard: View {
    @Bindable var model: HeldMessageModel
    var bodyMaxHeight: Double?

    public init(model: HeldMessageModel, bodyMaxHeight: Double? = nil) {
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
                    Image(systemName: "envelope.badge").foregroundStyle(.statusWaiting)
                }
                CappedScroll(maxHeight: PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: bodyMaxHeight)) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(verbatim: model.message.reason).font(.callout).foregroundStyle(.secondary)
                        Text(verbatim: model.message.excerpt).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.notThePerson {
                    Text(HeldMessageModel.notThePersonLine).font(.callout).foregroundStyle(.statusError)
                } else if model.answerFailed {
                    Text("Couldn't send your answer. Try again.", bundle: .module).font(.callout).foregroundStyle(.statusError)
                }
                HStack(spacing: Spacing.m) {
                    Button { Task { await model.answer(release: false) } } label: { Text("Drop", bundle: .module) }
                        .accessibilityIdentifier("held-message-drop")
                    Spacer(minLength: 0)
                    Button { Task { await model.answer(release: true) } } label: { Text("Release", bundle: .module) }
                        .accessibilityIdentifier("held-message-release")
                }
                .disabled(!model.canAct)
            }
            .padding(.vertical, Spacing.l)
            Divider()
        }
        .task {
            try? await Task.sleep(for: HeldMessageModel.armDelay)
            model.arm()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("held-message")
    }
}

/// One `HeldMessageCard` with its own model, kept while the message stays (`.id(message.id)` by the caller).
public struct HeldMessageRow: View {
    @State private var model: HeldMessageModel
    var bodyMaxHeight: Double?

    public init(
        message: HeldSessionMessage, hostName: String? = nil, bodyMaxHeight: Double? = nil,
        answer: @escaping @MainActor (String, Bool) async throws -> Void
    ) {
        _model = State(initialValue: HeldMessageModel(message: message, hostName: hostName, answer: answer))
        self.bodyMaxHeight = bodyMaxHeight
    }

    public var body: some View {
        HeldMessageCard(model: model, bodyMaxHeight: bodyMaxHeight)
    }
}
