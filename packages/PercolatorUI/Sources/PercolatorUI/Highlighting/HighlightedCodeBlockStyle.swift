import MarkdownView
import SwiftUI

enum HighlightedText {
    /// Colours `code` by `spans` (UTF-16 offsets). Invalid or out-of-range spans are skipped.
    static func attributed(_ code: String, spans: [HighlightSpan]) -> AttributedString {
        var result = AttributedString(code)
        let utf16 = code.utf16
        for span in spans {
            guard span.range.lowerBound >= 0, span.range.upperBound <= utf16.count, !span.range.isEmpty,
                  let color = color(for: span.kind),
                  let lower = utf16.index(utf16.startIndex, offsetBy: span.range.lowerBound, limitedBy: utf16.endIndex),
                  let upper = utf16.index(utf16.startIndex, offsetBy: span.range.upperBound, limitedBy: utf16.endIndex),
                  let from = AttributedString.Index(lower, within: result), let to = AttributedString.Index(upper, within: result)
            else { continue }
            result[from..<to].foregroundColor = color
        }
        return result
    }

    static func color(for kind: HighlightKind) -> Color? {
        switch kind {
        case .keyword: .pink
        case .string: .red
        case .comment: .secondary
        case .number: .purple
        case .function: .blue
        case .type: .teal
        case .property: .cyan
        case .constant: .orange
        case .added: .diffAdded
        case .removed: .diffRemoved
        case .operatorSymbol, .punctuation, .plain: nil
        }
    }

    /// Blocks above this size render plain: parsing them is not worth the wait.
    static let maxHighlightedLength = 200_000

    /// Shared by every code block and diff: it is stateless.
    static let highlighter: any CodeHighlighter = TreeSitterHighlighter()

    /// A highlight tagged with the source it was built from.
    struct Tagged<Source: Equatable>: Equatable {
        let source: Source
        let text: [AttributedString]
    }

    /// The cached highlight only when it was built from `source`; stale results (streaming) fall back to `plain`.
    static func pick<Source: Equatable>(_ cached: Tagged<Source>?, for source: Source, plain: [AttributedString]) -> [AttributedString] {
        if let cached, cached.source == source { return cached.text }
        return plain
    }

    /// Spans computed off the main actor; empty (plain text) for oversized input or on cancellation.
    static func spans(_ highlighter: any CodeHighlighter, code: String, language: String?) async -> [HighlightSpan] {
        guard code.utf16.count <= maxHighlightedLength else { return [] }
        return await cancellable { highlighter.spans(for: code, language: language) } ?? []
    }

    /// Runs `work` detached, cancelling it when the caller is cancelled.
    static func cancellable<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
        let task = Task.detached(priority: .userInitiated) { () -> T? in
            Task.isCancelled ? nil : work()
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

/// MarkdownView code blocks drawn with our tree-sitter highlighter instead of the bundled Highlightr.
struct HighlightedCodeBlockStyle: MarkdownCodeBlockStyle {
    let highlighter: any CodeHighlighter

    func makeBody(configuration: Configuration) -> some View {
        HighlightedCodeBlock(highlighter: highlighter, code: configuration.code, language: configuration.language)
    }
}

/// Shows plain monospaced text at once, then swaps in the highlighted text when the background pass finishes.
struct HighlightedCodeBlock: View {
    let highlighter: any CodeHighlighter
    let code: String
    let language: String?
    @State private var highlighted: HighlightedText.Tagged<String>?

    private struct Input: Hashable { let code: String; let language: String? }

    var body: some View {
        ScrollView(.horizontal) {
            Text(HighlightedText.pick(highlighted, for: code, plain: [AttributedString(code)])[0])
                .font(.callout.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.m)
        }
        .background(.quinary, in: .rect(cornerRadius: 10))
        .accessibilityIdentifier("code-block")
        .task(id: Input(code: code, language: language)) {
            let spans = await HighlightedText.spans(highlighter, code: code, language: language)
            guard !Task.isCancelled else { return }
            highlighted = spans.isEmpty ? nil : .init(source: code, text: [HighlightedText.attributed(code, spans: spans)])
        }
    }
}
