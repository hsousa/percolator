import PercolatorClient
import PercolatorProtocol
import SwiftUI

enum AnsweredQuestions {
    static let toolName = "AskUserQuestion"
}

/// A question record's fixed parts: the SwiftUI record and the drawn one (`CardRowLayout.record`) both use them. The
/// frame, band and paddings are the plain card's (`TranscriptStyle.card`, #1442).
enum QuestionRecordMetrics {
    /// The status symbol is a line mark (`TranscriptStyle.line`): the entries indent by its glyph and gap.
    static func textInset(_ line: TranscriptStyle.Line) -> Double { line.glyphSize + line.gap }
    /// Between compact entries, and between an entry's lines.
    static let entrySpacing = 9.0
    static let lineGap = Double(Spacing.xxs)
    /// The answer's arrow, and its gap before the answer text.
    static let answerIconWidth = 14.0
    static let answerIconGap = Double(Spacing.xs)
    /// Expanded: between the read-only cards.
    static let cardSpacing = 10.0

    static func symbol(_ outcome: QuestionRecord.Outcome) -> (String, SymbolSlot.Tint) {
        switch outcome {
        case .answered: ("checkmark.circle.fill", .success)
        case .skipped: ("arrow.uturn.forward.circle", .secondary)
        case .notAnswered: ("minus.circle", .tertiary)
        }
    }

    static func markSymbol(selected: Bool, multi: Bool) -> String {
        switch (multi, selected) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "square"
        case (false, true): "largecircle.fill.circle"
        case (false, false): "circle"
        }
    }
}

/// A finished question in the transcript (#939; the drawn twin is `CardRowLayout.record`): ✓ Answered (or Skipped, or
/// Not answered) with each question → answer and the note; Show question(s) expands it to the cards read-only
/// (expansion in `TranscriptRowState` under the row id, so it survives cell reuse).
struct QuestionRecordBlock: View {
    private typealias Metrics = QuestionRecordMetrics
    let tool: ToolRow
    let record: QuestionRecord
    @State private var localExpanded = false
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptStyle) private var style

    private var expanded: Bool { rowState?.isExpanded(tool.id, default: false) ?? localExpanded }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            if let rowState { rowState.toggle(tool.id, default: false) } else { localExpanded.toggle() }
        }
    }

    var body: some View {
        // The plain card frame (#1442): the status line on the band, then the entries or the read-only cards.
        TranscriptCard(header: { header }, content: entries)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question-record-\(tool.id)")
    }

    /// The compact entries, or (expanded) the read-only cards.
    @ViewBuilder private var entries: some View {
        if expanded {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                ForEach(Array(record.entries.enumerated()), id: \.offset) { index, entry in card(entry, index: index) }
            }
            .transition(.opacity)
        } else {
            VStack(alignment: .leading, spacing: Metrics.entrySpacing) {
                ForEach(Array(record.entries.enumerated()), id: \.offset) { index, entry in compact(entry, index: index) }
            }
        }
    }

    private var header: some View {
        let (symbol, tint) = Metrics.symbol(record.outcome)
        return HStack(spacing: style.line.gap) {
            Image(systemName: symbol).font(.system(size: style.line.glyphSize))
                .foregroundStyle(Self.style(tint))
                .frame(width: style.line.glyphSize)
                .accessibilityHidden(true)
            Text(verbatim: QuestionRecord.title(record.outcome, count: record.entries.count))
                .font(TranscriptType.metadata).foregroundStyle(.secondary)
            Spacer(minLength: Spacing.s)
            Button(action: toggle) {
                HStack(spacing: Spacing.xs) {
                    Text(verbatim: QuestionRecord.toggleTitle(expanded: expanded, count: record.entries.count))
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(TranscriptType.metadata).foregroundStyle(.tint)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
            .accessibilityIdentifier("question-record-toggle-\(tool.id)")
        }
    }

    private func compact(_ entry: QuestionRecord.Entry, index: Int) -> some View {
        VStack(alignment: .leading, spacing: Metrics.lineGap) {
            // Selectable text exposes a value, not a label: each element states its label (`children: .ignore`).
            InlineMarkdownText(entry.question).font(.callout).foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: InlineMarkdown.plainText(entry.question)))
                .accessibilityIdentifier("answered-question-\(tool.id)-\(index)")
            if let shown = entry.shownAnswer {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.answerIconGap) {
                    Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary).frame(width: Metrics.answerIconWidth)
                    InlineMarkdownText(shown).font(TranscriptType.prose)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: InlineMarkdown.plainText(shown)))
                .accessibilityIdentifier("answered-answer-\(tool.id)-\(index)")
            }
            if let notes = entry.notes {
                Text("Note: \(notes)", bundle: .module).font(.callout).foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Note: \(notes)", bundle: .module))
                    .accessibilityIdentifier("answered-notes-\(tool.id)-\(index)")
            }
        }
        .textSelection(.enabled)
        .padding(.leading, Metrics.textInset(style.line))
    }

    /// One question as the live card draws it, read-only: answered, the options not chosen dim.
    private func card(_ entry: QuestionRecord.Entry, index: Int) -> some View {
        let dims = record.outcome == .answered
        return PendingCard {
            PendingCardHeader(eyebrow: entry.header, text: entry.question, textID: "record-question-\(tool.id)-\(index)")
            ForEach(Array(entry.options.enumerated()), id: \.offset) { optionIndex, option in
                let chosen = entry.chosen.contains(optionIndex)
                PendingCardHairline()
                QuestionOptionRowContent(option: option, selected: chosen, multi: entry.multiSelect)
                    .opacity(dims && !chosen ? style.requestCard.dimmedOpacity : 1)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("record-option-\(tool.id)-\(index)-\(optionIndex)")
            }
            if let other = entry.other {
                PendingCardHairline()
                QuestionOptionRowContent(selected: true, multi: entry.multiSelect,
                                         description: String(localized: "Your answer", bundle: .module)) {
                    InlineMarkdownText(other).font(TranscriptType.prose).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("record-other-\(tool.id)-\(index)")
            }
            if let notes = entry.notes {
                PendingCardHairline()
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Note", bundle: .module).textCase(.uppercase).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(verbatim: notes).font(.callout).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("record-notes-\(tool.id)-\(index)")
                }
                .padding(style.card.padding)
            }
            if let preview = entry.preview {
                PendingCardHairline()
                QuestionPreviewBox(preview: preview)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: QuestionDraft.previewText(preview)))
                    .accessibilityIdentifier("answered-preview-\(tool.id)-\(index)")
                    .padding(style.card.padding)
            }
        }
        .textSelection(.enabled)
    }

    private static func style(_ tint: SymbolSlot.Tint) -> AnyShapeStyle {
        switch tint {
        case .success: AnyShapeStyle(Color.statusSuccess)
        case .tertiary: AnyShapeStyle(.tertiary)
        default: AnyShapeStyle(.secondary)
        }
    }
}

/// A preview as the question card and the record draw it: monospaced, verbatim (one wrapping code fence dropped),
/// scrollable both ways up to `ToolBodyMetrics.maxContentHeight`.
struct QuestionPreviewBox: View {
    let preview: String
    /// false: no background or border (the question card's pane draws one around all its stacked previews).
    var framed = true
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        let box = ScrollView([.vertical, .horizontal]) {
            Text(verbatim: QuestionDraft.previewText(preview))
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize()
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: ToolBodyMetrics.maxContentHeight)
        .fixedSize(horizontal: false, vertical: true)
        if framed {
            box
                .background(.quaternary.opacity(style.requestCard.previewFillOpacity),
                            in: .rect(cornerRadius: style.requestCard.previewCornerRadius))
        } else {
            box
        }
    }
}
