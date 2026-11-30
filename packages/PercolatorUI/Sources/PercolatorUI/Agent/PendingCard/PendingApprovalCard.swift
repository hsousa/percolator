import SwiftUI

/// A tool approval, spawn approval or held message as a pending card (#941): the chip over a `PendingCard` of header
/// (eyebrow + question), the request in full (scrolling past the cap), then Deny | Allow. Ids come from the content.
struct PendingApprovalCard: View {
    let content: PendingApprovalContent
    /// The buttons work (not answering, armed, not refused).
    let canAct: Bool
    /// ⌘⌫ / ⌘↩ answer (the card is the surface's current request).
    let bindsShortcuts: Bool
    /// An error line above the footer (a refusal, a failed send).
    var notice: String?
    var bodyMaxHeight: Double?
    let deny: () -> Void
    let allow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PendingChip()
            PendingCard {
                PendingCardHeader(eyebrow: content.eyebrow, text: content.question, textID: content.cardID + "-question")
                if let meta = content.meta {
                    PendingCardHairline()
                    Text(verbatim: meta).font(.callout).foregroundStyle(.secondary)
                        .padding(.horizontal, PendingCardStyle.horizontalPadding).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                PendingCardHairline()
                CappedScroll(maxHeight: PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: bodyMaxHeight)) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        if let secondary = content.secondary, !secondary.isEmpty {
                            Text(verbatim: secondary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        requestText
                        if let line = content.footnote {
                            Text(verbatim: line).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, PendingCardStyle.horizontalPadding)
                    .padding(.vertical, PendingCardStyle.rowVerticalPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let notice {
                    Text(verbatim: notice).font(.callout).foregroundStyle(.statusError)
                        .padding(.horizontal, PendingCardStyle.horizontalPadding).padding(.bottom, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                footer
            }
            .background(.background, in: .rect(cornerRadius: PendingCardStyle.cornerRadius))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(content.cardID)
    }

    @ViewBuilder private var requestText: some View {
        if let lines = content.lines {
            // Parts, not one `Text`: a wrapped value stays right of its indent and label.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        if line.depth > 0 { Text(verbatim: String(repeating: "  ", count: line.depth)) }
                        if let label = line.label { Text(verbatim: line.value.isEmpty ? "\(label):" : "\(label): ") }
                        // An empty line keeps its height.
                        Text(verbatim: line.value.isEmpty && line.label == nil ? " " : line.value).textSelection(.enabled)
                    }
                }
            }
            .font(.callout.monospaced())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("approval-command")
        } else if content.kind == .tool {
            Text(verbatim: content.body).font(.callout.monospaced()).textSelection(.enabled)
                .accessibilityIdentifier("approval-command")
        } else {
            HStack(alignment: .top, spacing: Spacing.m) {
                Rectangle().fill(PendingCardStyle.hairline).frame(width: 3)
                Text(verbatim: content.body).font(TranscriptType.prose).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        PendingCardFooter {
            Button(action: deny) {
                PendingCardButtonLabel(title: Text(verbatim: content.denyTitle), keys: bindsShortcuts ? ["⌘", "⌫"] : [])
            }
            .buttonStyle(PendingCardButtonStyle(destructive: true))
            .keyboardShortcut(bindsShortcuts ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            .accessibilityIdentifier(content.denyID)
        } trailing: {
            Button(action: allow) {
                PendingCardButtonLabel(title: Text(verbatim: content.allowTitle), keys: bindsShortcuts ? ["⌘", "↩"] : [], onAccent: true)
            }
            .buttonStyle(PendingCardButtonStyle(prominent: true))
            .keyboardShortcut(bindsShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .accessibilityIdentifier(content.allowID)
        }
        .disabled(!canAct)
    }
}
