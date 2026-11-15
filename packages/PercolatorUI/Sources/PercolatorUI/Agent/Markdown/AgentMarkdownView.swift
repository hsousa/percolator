import SwiftUI

/// A finished agent message drawn by our own renderer (ADR 0009): its blocks from `MarkdownBlockCache` (usually
/// prepared off the main thread by `MarkdownPrewarm`, #556), drawn by `AgentMarkdownBlocks`. Never parses (#629): an
/// unparsed text is a `PendingMarkdown` until its off-main parse lands. Equatable on its text and row, so its blocks are
/// looked up again only when they change.
struct AgentMarkdownView: View, Equatable {
    let text: String
    /// The transcript row (thumbnails are cached per row); nil: no file links, file images stay prose.
    let fileRow: String?
    /// The row's last streamed blocks, when it streamed exactly this text: shown while the finished parse is pending.
    var streamed: [AgentMarkdownBlock]?
    @Environment(\.markdownParses) private var injected
    @Environment(\.markdownParsesOnMiss) private var parsesOnMiss

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text && lhs.fileRow == rhs.fileRow }

    var body: some View {
        let parses = injected ?? .shared
        if let blocks = parses.cache.cached(text, linkingFiles: fileRow != nil)
            ?? (parsesOnMiss ? parses.cache.parse(text, linkingFiles: fileRow != nil) : nil) {
            AgentMarkdownBlocks(blocks: blocks, fileRow: fileRow)
        } else {
            PendingMarkdown(text: text, fileRow: fileRow, streamed: streamed, parses: parses)
        }
    }
}

/// What a finished text whose parse is pending shows: its parsed blocks once cached, else the blocks it streamed (the
/// same render), else a skeleton. Never the raw text: nothing on screen changes from unrendered to rendered.
enum PendingMarkdownShown: Equatable {
    /// `finished`: the cached parse (file links and images apply), else the streamed blocks.
    case blocks([AgentMarkdownBlock], finished: Bool)
    case skeleton

    static func choose(cached: [AgentMarkdownBlock]?, streamed: [AgentMarkdownBlock]?) -> Self {
        if let cached { return .blocks(cached, finished: true) }
        if let streamed, !streamed.isEmpty { return .blocks(streamed, finished: false) }
        return .skeleton
    }

    var isSkeleton: Bool { self == .skeleton }
}

/// A finished text not parsed yet: asks `MarkdownParses` for it and redraws as parses land. The skeleton fades into
/// the render; streamed blocks become the finished ones in place (one view identity, nothing fades).
struct PendingMarkdown: View {
    let text: String
    let fileRow: String?
    let streamed: [AgentMarkdownBlock]?
    let parses: MarkdownParses
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = self.shown
        ZStack(alignment: .topLeading) {
            switch shown {
            case .blocks(let blocks, let finished):
                AgentMarkdownBlocks(blocks: blocks, fileRow: finished ? fileRow : nil).transition(fade)
            case .skeleton:
                MarkdownSkeleton(text: text).transition(fade)
            }
        }
        .onAppear { parses.request(text, linkingFiles: fileRow != nil) }
        // Same view, other text (a preview's file rewritten before its parse landed): ask for that one too.
        .onChange(of: text) { _, new in parses.request(new, linkingFiles: fileRow != nil) }
    }

    /// Only the opacity animates: the row's height change is the table's, never animated (measurement).
    private var fade: AnyTransition { .opacity.animation(Motion.toggle(reduceMotion: reduceMotion)) }

    /// Reads `landed`, so a landing redraws this view (and only views still pending).
    private var shown: PendingMarkdownShown {
        _ = parses.landed
        return PendingMarkdownShown.choose(cached: parses.cache.cached(text, linkingFiles: fileRow != nil), streamed: streamed)
    }
}

/// Stand-in lines for text not parsed yet, as tall as the estimate for it at the width it gets
/// (`RowHeightEstimator.markdown`), so the row keeps the height the table gave it while it waits.
struct MarkdownSkeleton: View {
    let text: String

    var body: some View {
        MarkdownSkeletonLayout(text: text) {
            Canvas { context, size in
                let line = RowHeightEstimator.markdownLineHeight
                let bar = RowHeightEstimator.proseLineHeight * 0.6
                var top = 0.0
                var index = 0
                while top + line <= size.height + 0.5 {
                    // Every fourth line ends short, like a paragraph's last line.
                    let full = min(size.width, TranscriptType.proseWidth(bodySize: TranscriptType.designBodySize))
                    let width = full * (index % 4 == 3 ? 0.55 : 0.92)
                    let rect = CGRect(x: 0, y: top + (line - bar) / 2, width: width, height: bar)
                    context.fill(Path(roundedRect: rect, cornerRadius: bar / 2), with: .style(.quaternary))
                    top += line
                    index += 1
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Lays its one child out at the proposed width and the Markdown estimate's height there; reads no text layout.
struct MarkdownSkeletonLayout: Layout {
    let text: String

    /// The last width asked and its height: layout asks several times per pass, the estimate scans the whole text.
    struct Cache {
        var width: Double?
        var height = 0.0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(width: Double) -> CGSize {
        CGSize(width: width, height: RowHeightEstimator.markdown(text, width: width))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = Double(proposal.width ?? ContentWidth.conversation)
        if cache.width != width { cache = Cache(width: width, height: Double(sizeThatFits(width: width).height)) }
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Agent Markdown blocks (finished or streaming): prose as `ProseText`, code as `HighlightedCodeBlock`, tables as
/// `MarkdownTableView`, file images as `InlineFileImage`.
struct AgentMarkdownBlocks: View {
    let blocks: [AgentMarkdownBlock]
    /// The transcript row file images are cached under; nil: no images (streaming text has none).
    let fileRow: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let rows): ProseRows(rows: rows)
                case .code(let code, let language):
                    HighlightedCodeBlock(code: code, language: language)
                case .table(let table): MarkdownTableView(table: table)
                case .rule: Divider()
                case .image(let path, let caption):
                    if let fileRow { InlineFileImage(path: path, caption: caption, row: fileRow) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
