import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What an answered `AskUserQuestion` row shows (#407): each answer from `ToolResult.questionAnswers` with its question's
/// header from the tool call. Nil for any other row or one without answers (it stays a `ToolLine`).
enum AnsweredQuestions {
    static let toolName = "AskUserQuestion"

    struct Entry: Equatable {
        let header: String?
        let answer: QuestionAnswer
    }

    static func entries(for tool: ToolRow) -> [Entry]? {
        guard tool.name == toolName, let answers = tool.result?.questionAnswers, !answers.isEmpty else { return nil }
        var headers: [String: String] = [:]
        for question in tool.input["questions"]?.arrayValue ?? [] {
            if let text = question["question"]?.stringValue, let header = question["header"]?.stringValue { headers[text] = headers[text] ?? header }
        }
        return answers.map { Entry(header: headers[$0.question], answer: $0) }
    }
}

/// The card's fixed parts: the view draws with them and `RowHeightEstimator` estimates with them.
enum AnsweredQuestionsMetrics {
    /// The "Answered" caption line (metadata).
    static let headerHeight = 14.0
    /// Space between the caption and each entry, and between an entry's lines.
    static let spacing = Double(Spacing.s)
    /// The header caption above a question.
    static let entryHeaderHeight = 14.0
    /// The collapsed "Preview" disclosure line of an entry with a preview.
    static let previewToggleHeight = 20.0
    /// The icon tile, and its gap before the text column.
    static let iconTile = 18.0
    static let iconGap = Double(Spacing.m)
    static var textInset: Double { iconTile + iconGap }
    /// The answer's arrow, and its gap before the answer text.
    static let answerIconWidth = 14.0
    static let answerIconGap = Double(Spacing.xs)
}

/// An answered question card in the transcript: question → answer, the person's notes, and the chosen option's preview
/// behind a disclosure (expansion in `TranscriptRowState` under the row id, so it survives cell reuse).
struct AnsweredQuestionsBlock: View {
    private typealias Metrics = AnsweredQuestionsMetrics
    let tool: ToolRow
    let entries: [AnsweredQuestions.Entry]
    /// Open previews by entry, used where no `TranscriptRowState` is in the environment.
    @State private var localExpanded: Set<Int> = []
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Each entry's preview opens on its own (`TranscriptRowState.previewKey`).
    private func expanded(_ index: Int) -> Bool {
        rowState?.isExpanded(TranscriptRowState.previewKey(tool.id, entry: index), default: false) ?? localExpanded.contains(index)
    }

    private func toggle(_ index: Int) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            if let rowState {
                rowState.toggle(TranscriptRowState.previewKey(tool.id, entry: index), default: false)
            } else if localExpanded.remove(index) == nil {
                localExpanded.insert(index)
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.iconGap) {
            Image(systemName: "checkmark.bubble")
                .font(.caption).frame(width: Metrics.iconTile, height: Metrics.iconTile)
                .background(.quaternary, in: .rect(cornerRadius: 5))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                Text("Answered", bundle: .module).font(TranscriptType.metadata).foregroundStyle(.secondary)
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in entryView(entry, index: index) }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answered-questions-\(tool.id)")
    }

    private func entryView(_ entry: AnsweredQuestions.Entry, index: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let header = entry.header { InlineMarkdownText(header).font(TranscriptType.metadata).foregroundStyle(.secondary) }
            // Selectable text exposes a value, not a label: each element states its label (`children: .ignore`).
            InlineMarkdownText(entry.answer.question).font(TranscriptType.prose).foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: InlineMarkdown.plainText(entry.answer.question)))
                .accessibilityIdentifier("answered-question-\(tool.id)-\(index)")
            HStack(alignment: .firstTextBaseline, spacing: Metrics.answerIconGap) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary).frame(width: Metrics.answerIconWidth)
                InlineMarkdownText(entry.answer.answer).font(TranscriptType.prose.weight(.semibold))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: InlineMarkdown.plainText(entry.answer.answer)))
            .accessibilityIdentifier("answered-answer-\(tool.id)-\(index)")
            if let notes = entry.answer.notes {
                Text("Notes: \(notes)", bundle: .module).font(TranscriptType.prose).foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Notes: \(notes)", bundle: .module))
                    .accessibilityIdentifier("answered-notes-\(tool.id)-\(index)")
            }
            if let preview = entry.answer.preview { previewView(preview, index: index) }
        }
        .textSelection(.enabled)
    }

    private func previewView(_ preview: String, index: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Button { toggle(index) } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "chevron.right").font(.caption2).rotationEffect(.degrees(expanded(index) ? 90 : 0))
                    Text("Preview", bundle: .module).font(TranscriptType.metadata)
                }
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded(index) ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
            .accessibilityIdentifier("answered-preview-toggle-\(tool.id)-\(index)")
            if expanded(index) {
                QuestionPreviewBox(preview: preview)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: QuestionDraft.previewText(preview)))
                    .accessibilityIdentifier("answered-preview-\(tool.id)-\(index)")
                    .transition(.opacity)
            }
        }
    }
}

/// A preview as the question card and the answered card draw it: monospaced, verbatim (one wrapping code fence dropped),
/// scrollable both ways up to `ToolBodyMetrics.maxContentHeight`.
struct QuestionPreviewBox: View {
    let preview: String
    /// false: no background or border (the question card's pane draws one around all its stacked previews).
    var framed = true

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
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
        } else {
            box
        }
    }
}
