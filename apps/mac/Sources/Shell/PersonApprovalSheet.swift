import PercolatorUI
import SwiftUI

/// A person-only request from a client that isn't the person (#492, ADR 0005), shown by the active window of the host
/// that asked. Allow once or Deny only; Return denies (`PersonApprovalSheetModel.returnKeyAllows`); Escape does nothing.
struct PersonApprovalSheet: View {
    let model: PersonApprovalSheetModel

    var body: some View {
        // Twice a second: the buttons arm by the clock.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let canAct = model.canAct(now: context.date)
            let armed = model.isArmed(now: context.date)
            VStack(alignment: .leading, spacing: Spacing.l) {
                if let hostLine = model.hostLine {
                    Text(verbatim: hostLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("person-approval-host")
                }
                Text(verbatim: model.title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("person-approval-summary")
                Text(verbatim: model.originLine)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("person-approval-origin")
                Text(verbatim: PersonApprovalSheetModel.warningLine)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.notThePerson {
                    Text(verbatim: PersonApprovalSheetModel.notThePersonLine)
                        .font(.callout)
                        .foregroundStyle(.statusError)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("person-approval-error")
                } else if model.answerFailed {
                    Text("Couldn't send your answer. Try again.")
                        .font(.callout)
                        .foregroundStyle(.statusError)
                        .accessibilityIdentifier("person-approval-error")
                }
                HStack {
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Deny", role: .destructive) { send(allow: false) }
                        .keyboardShortcut(.return, modifiers: [])
                        .disabled(!canAct)
                        .accessibilityIdentifier("person-approval-deny")
                    Button("Allow Once") { send(allow: true) }
                        .buttonStyle(.bordered)
                        .disabled(!canAct)
                        .accessibilityIdentifier("person-approval-allow")
                }
                Text("Check the request before you choose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    // Kept in the layout, so nothing moves once the buttons arm.
                    .opacity(armed ? 0 : 1)
                    .accessibilityHidden(armed)
            }
        }
        // Every presentation arms again (back from behind another sheet, or in another window).
        .onAppear { model.markShown() }
        .padding(Spacing.xl)
        .frame(width: 440)
        .interactiveDismissDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("person-approval-sheet")
    }

    private func send(allow: Bool) {
        Task { await model.answer(allow: allow) }
    }
}
