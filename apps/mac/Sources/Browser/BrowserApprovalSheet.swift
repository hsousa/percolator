import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The prompt for an agent's first use of a site in a project (#321), shown by the window viewing the agent's session.
/// A program outside Percolator acting as the agent (#547) is named, with only Deny / Allow for this program.
/// Return denies (`BrowserApprovalSheetModel.returnKeyAnswer`); Escape does nothing.
struct BrowserApprovalSheet: View {
    let model: BrowserApprovalSheetModel

    var body: some View {
        // Twice a second: the buttons arm by the clock.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let canAct = model.canAct(now: context.date)
            let armed = model.isArmed(now: context.date)
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text(verbatim: model.title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let askerLine = model.askerLine {
                    Text(verbatim: askerLine)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("browser-approval-asker")
                }
                if let url = model.request.url {
                    Text(verbatim: url)
                        .font(.callout.monospaced())
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(url)
                        .accessibilityIdentifier("browser-approval-url")
                }
                Text(verbatim: model.consentLine)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser-approval-consent")
                if model.showsFirstGrantNote {
                    Text(verbatim: BrowserApprovalSheetModel.firstGrantLine)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("browser-approval-first-grant")
                }
                if model.notThePerson {
                    Text(verbatim: PersonVerification.refusal)
                        .font(.callout)
                        .foregroundStyle(.statusError)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("browser-approval-error")
                } else if model.answerFailed {
                    Text("Couldn't send your answer. Try again.")
                        .font(.callout)
                        .foregroundStyle(.statusError)
                        .accessibilityIdentifier("browser-approval-error")
                }
                HStack {
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Deny", role: .destructive) { send(.deny) }
                        .keyboardShortcut(.return, modifiers: [])
                        .disabled(!canAct)
                        .accessibilityIdentifier("browser-approval-deny")
                    Button(model.allowOnceTitle) { send(.allowOnce) }
                        .help(model.allowOnceHelp)
                        .disabled(!canAct)
                        .accessibilityIdentifier("browser-approval-allow-once")
                    if model.offersRememberedAllow {
                        Button("Allow") { send(.allow) }
                            .buttonStyle(.bordered)
                            .disabled(!canAct)
                            .accessibilityIdentifier("browser-approval-allow")
                    }
                }
                Text("Check the site before you choose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    // Kept in the layout, so nothing moves once the buttons arm.
                    .opacity(armed ? 0 : 1)
                    .accessibilityHidden(armed)
            }
        }
        // Every presentation arms again (the sheet can move to another window).
        .onAppear { model.markShown() }
        .padding(Spacing.xl)
        .frame(width: 440)
        .interactiveDismissDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-approval-sheet")
    }

    private func send(_ answer: BrowserApprovalAnswer) {
        Task { await model.answer(answer) }
    }
}
