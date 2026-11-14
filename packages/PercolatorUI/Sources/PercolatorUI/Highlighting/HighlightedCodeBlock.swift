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

    /// What a code block draws: its cached highlight (prepared ahead, #556), else this view's own finished pass, else
    /// plain text.
    static func shown(_ code: String, language: String?, cache: CodeHighlightCache,
                      highlighted: Tagged<String>?) -> AttributedString {
        cache.text(code, language: language) ?? pick(highlighted, for: code, plain: [AttributedString(code)])[0]
    }

    /// A code block's pass: `cache`'s entry (kept by the view, so an eviction while shown never reverts to plain),
    /// else highlighted off the main actor into `cache`; nil on cancellation.
    static func highlight(_ code: String, language: String?, cache: CodeHighlightCache,
                          highlighter: any CodeHighlighter) async -> AttributedString? {
        if let hit = cache.text(code, language: language) { return hit }
        return await cancellable { cache.highlighted(code, language: language, highlighter: highlighter) }
    }

    /// Runs `work` detached, cancelling it when the caller is cancelled.
    static func cancellable<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
        let task = Task.detached(priority: .userInitiated) { () -> T? in
            Task.isCancelled ? nil : work()
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

/// What `HighlightedCodeBlock` draws, shared with `RowHeightEstimator.markdown`.
enum CodeBlockMetrics {
    /// Inset around the code, each side.
    static let padding = Spacing.m
    /// One line of `.callout.monospaced()` on macOS (taller on iOS: the estimate only errs short there).
    static let lineHeight = 15.0
    /// The language + copy strip above the code (`CodeBlockHeader`, #92), fixed so the estimate stays exact.
    static let headerHeight = 22.0
}

/// Shows its cached highlight at once; on a miss plain monospaced text, then the highlighted text when the background
/// pass finishes (which fills the cache).
/// Always `HighlightedText.highlighter`: the cache is keyed by code and language only.
struct HighlightedCodeBlock: View {
    let code: String
    let language: String?
    var cache: CodeHighlightCache = .shared
    @State private var highlighted: HighlightedText.Tagged<String>?

    private struct Input: Hashable { let code: String; let language: String? }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CodeBlockHeader(code: code, language: language)
            ScrollView(.horizontal) {
                Text(HighlightedText.shown(code, language: language, cache: cache, highlighted: highlighted))
                    .font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(CodeBlockMetrics.padding)
            }
            .accessibilityIdentifier("code-block")
        }
        .background(.quinary, in: .rect(cornerRadius: 10))
        .task(id: Input(code: code, language: language)) {
            guard let text = await HighlightedText.highlight(
                code, language: language, cache: cache, highlighter: HighlightedText.highlighter), !Task.isCancelled
            else { return }
            highlighted = .init(source: code, text: [text])
        }
    }
}
