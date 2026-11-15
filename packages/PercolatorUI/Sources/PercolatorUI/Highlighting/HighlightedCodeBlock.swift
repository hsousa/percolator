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
        case .added: .diffAdded
        case .removed: .diffRemoved
        default: syntaxColor(for: kind)?.color
        }
    }

    /// A code kind's `SyntaxPalette` colour; nil for diff marks and what draws in the text colour.
    static func syntaxColor(for kind: HighlightKind) -> AppearanceColor? {
        switch kind {
        case .keyword: SyntaxPalette.keyword
        case .string: SyntaxPalette.string
        case .comment: SyntaxPalette.comment
        case .number, .constant: SyntaxPalette.number
        case .function: SyntaxPalette.function
        case .type: SyntaxPalette.type
        case .property: SyntaxPalette.property
        case .added, .removed, .operatorSymbol, .punctuation, .plain: nil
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

    /// What a code block draws: this view's own finished pass for this input (no cache key built: it copies the whole
    /// code, #639), else its cached highlight (prepared ahead, #556), else plain text. The view's pass is the cache's
    /// entry or a fresh highlight of the same input, so the order changes no text.
    static func shown(_ code: String, language: String?, cache: CodeHighlightCache,
                      highlighted: Tagged<CodeInput>?) -> AttributedString {
        // String `==` is a pointer check while the row keeps handing in the same storage.
        if let highlighted, highlighted.source.language == language, highlighted.source.code == code {
            return highlighted.text[0]
        }
        return cache.text(code, language: language) ?? AttributedString(code)
    }

    /// What a code block's highlight was built from.
    struct CodeInput: Hashable { let code: String; let language: String? }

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
    /// Inset left, right and below the code (#660).
    static let padding = Double(Spacing.l)
    /// Inset above the code, under the header strip.
    static let topPadding = Double(Spacing.xs)
    /// Extra space between code lines (12/18 on macOS).
    static let lineSpacing = 3.0
    /// One line of `.callout.monospaced()` on macOS (about 14.2) with its line spacing (taller on iOS: the estimate only
    /// errs short).
    static let lineHeight = 14.0 + lineSpacing
    /// The language + copy strip above the code (`CodeBlockHeader`, #92), fixed so the estimate stays exact.
    static let headerHeight = 22.0
    /// Everything a block adds around its lines: header, insets, less the line spacing the last line doesn't take.
    static let chrome = headerHeight + topPadding + padding - lineSpacing
}

/// Shows its cached highlight at once; on a miss plain monospaced text, then the highlighted text when the background
/// pass finishes (which fills the cache).
/// Always `HighlightedText.highlighter`: the cache is keyed by code and language only.
struct HighlightedCodeBlock: View {
    let code: String
    let language: String?
    var cache: CodeHighlightCache = .shared
    @State private var highlighted: HighlightedText.Tagged<HighlightedText.CodeInput>?

    var body: some View {
        let input = HighlightedText.CodeInput(code: code, language: language)
        VStack(alignment: .leading, spacing: 0) {
            CodeBlockHeader(code: code, language: language)
            ScrollView(.horizontal) {
                Text(HighlightedText.shown(code, language: language, cache: cache, highlighted: highlighted))
                    .font(.callout.monospaced()).lineSpacing(CodeBlockMetrics.lineSpacing).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CodeBlockMetrics.padding)
                    .padding(.top, CodeBlockMetrics.topPadding)
                    .padding(.bottom, CodeBlockMetrics.padding)
            }
            .accessibilityIdentifier("code-block")
        }
        .background(SyntaxPalette.fill.color, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        .task(id: input) {
            guard let text = await HighlightedText.highlight(
                code, language: language, cache: cache, highlighter: HighlightedText.highlighter), !Task.isCancelled
            else { return }
            highlighted = .init(source: input, text: [text])
        }
    }
}
