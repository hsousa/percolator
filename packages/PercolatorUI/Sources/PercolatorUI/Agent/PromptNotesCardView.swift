import SwiftUI

/// `PromptNotesLayout`'s SwiftUI twin: what `PromptBlock`'s bubble holds for a message made from notes.
struct PromptNotesCardView: View {
    let card: PromptNotesCard
    let messageID: String
    let isExpanded: (_ key: String) -> Bool
    let toggle: (_ key: String) -> Void
    @Environment(\.transcriptStyle) private var style
    /// The prose body size, following Dynamic Type: the text's line spacing scales with it.
    @ScaledMetric(relativeTo: .body) private var bodySize = TranscriptType.defaultBodySize

    private var showsDetails: Bool { isExpanded(PromptNotesKeys.details(messageID)) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            if let message = card.message { messageText(message) }
            ForEach(card.sections.indices, id: \.self) { index in section(card.sections[index]) }
            if card.hasDetails {
                Button { toggle(PromptNotesKeys.details(messageID)) } label: {
                    Text(verbatim: showsDetails ? PromptNotesKeys.hideDetails : PromptNotesKeys.showDetails)
                        .font(.callout).foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsDetails ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
                .accessibilityIdentifier("prompt-details-\(messageID)")
            }
        }
        .frame(minWidth: card.hasDetails ? style.card.minWidth - 2 * PromptBubbleMetrics.horizontalPadding : nil, alignment: .leading)
    }

    private func messageText(_ message: String) -> some View {
        ClampProposalLayout(height: PromptBubbleMetrics.clampHeight) {
            ViewThatFits(in: .vertical) {
                prose(message)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    let key = PromptNotesKeys.message(messageID)
                    if isExpanded(key) {
                        prose(message)
                    } else {
                        prose(message).frame(height: PromptBubbleMetrics.clampHeight, alignment: .top).clipped()
                            .mask {
                                VStack(spacing: 0) {
                                    Color.black
                                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                        .frame(height: PromptBubbleMetrics.fadeHeight)
                                }
                            }
                            // Nothing to select or press in the text the clamp hides.
                            .contentShape(.rect)
                    }
                    Button { toggle(key) } label: {
                        Text(isExpanded(key) ? "Show less" : "Show more", bundle: .module).font(.callout).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("prompt-show-more-\(messageID)")
                }
            }
        }
    }

    private func prose(_ text: String) -> some View {
        Text(verbatim: text).font(TranscriptType.prose).lineSpacing(TranscriptType.lineSpacing(bodySize: bodySize))
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ section: PromptNotesCard.Section) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let title = section.title {
                Text(verbatim: title).font(TranscriptType.metadata).foregroundStyle(.secondary).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: Spacing.m) {
                ForEach(section.notes, id: \.number) { note in
                    LineStack {
                        RowIcon(symbol: note.symbol, style: AnyShapeStyle(.secondary))
                    } content: {
                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            VStack(alignment: .leading, spacing: Spacing.xxs) {
                                if !note.text.isEmpty { prose(note.text) }
                                if let caption = note.caption {
                                    Text(verbatim: caption).font(TranscriptType.metadata).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: note.accessibilityLabel))
                            if showsDetails { details(note) }
                        }
                    }
                }
            }
        }
    }

    private func details(_ note: PromptNotesCard.Note) -> some View {
        ForEach(note.details, id: \.name) { detail in
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: detail.name).font(TranscriptType.metadata).foregroundStyle(.secondary)
                Text(verbatim: detail.text).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
        .transition(.opacity)
    }
}
