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
    @State private var kept = PendingMarkdownKept()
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

    /// Reads `landed` until its own parse is in, so a landing redraws only views still pending.
    private var shown: PendingMarkdownShown {
        let linkingFiles = fileRow != nil
        if let blocks = kept.blocks(of: text, linkingFiles: linkingFiles) { return .blocks(blocks, finished: true) }
        _ = parses.landed
        let cached = parses.cache.cached(text, linkingFiles: linkingFiles)
        if let cached { kept.keep(cached, of: text, linkingFiles: linkingFiles) }
        return PendingMarkdownShown.choose(cached: cached, streamed: streamed)
    }
}

/// The parsed blocks a view shows, for as long as it shows that text: the cache may drop them while they are on screen
/// (many texts elsewhere, #1661). A cache, not view state (as `PanelMarkdownPrevious`).
@MainActor final class PendingMarkdownKept {
    private var text: String?
    private var linkingFiles = false
    private var blocks: [AgentMarkdownBlock] = []

    func blocks(of text: String, linkingFiles: Bool) -> [AgentMarkdownBlock]? {
        self.text == text && self.linkingFiles == linkingFiles ? blocks : nil
    }

    func keep(_ blocks: [AgentMarkdownBlock], of text: String, linkingFiles: Bool) {
        self.text = text
        self.linkingFiles = linkingFiles
        self.blocks = blocks
    }
}

/// Stand-in lines for text not parsed yet: a line per source line, up to `maxLines` (a preview tab waiting on a long
/// file's parse, #629).
struct MarkdownSkeleton: View {
    let text: String
    /// One prose line and its spacing at the design size, and a bar's height on it.
    nonisolated static let lineHeight = 17 + TranscriptType.lineSpacing(bodySize: TranscriptType.designBodySize)
    nonisolated static let barHeight = 17 * 0.6
    nonisolated static let maxLines = 12

    var body: some View {
        MarkdownSkeletonLayout(text: text) {
            Canvas { context, size in
                let line = Self.lineHeight
                let bar = Self.barHeight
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

/// Lays its one child out at the proposed width and a line per source line (at most `MarkdownSkeleton.maxLines`);
/// reads no text layout.
struct MarkdownSkeletonLayout: Layout {
    /// Lines shown: counted once, stopping at `maxLines` (a long file is never scanned whole).
    let lines: Int

    init(text: String) {
        var lines = 1
        for character in text.utf8 where character == UInt8(ascii: "\n") {
            lines += 1
            if lines >= MarkdownSkeleton.maxLines { break }
        }
        self.lines = lines
    }

    func sizeThatFits(width: Double) -> CGSize {
        CGSize(width: width, height: Double(lines) * MarkdownSkeleton.lineHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        sizeThatFits(width: Double(proposal.width ?? ContentWidth.conversation))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Agent Markdown blocks (finished or streaming): prose as `ProseText`, code as `HighlightedCodeBlock`, tables as
/// `MarkdownTableView`, file images as `InlineFileImage`, a panel's remote ones as `PanelRemoteImage`.
struct AgentMarkdownBlocks: View {
    let blocks: [AgentMarkdownBlock]
    /// The transcript row file images are cached under; nil: no images (streaming text has none).
    let fileRow: String?
    @Environment(\.stepsProse) private var stepsProse

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let rows):
                    if stepsProse {
                        PanelStepped(length: index + (rows.first?.text.characters.count ?? 0)) { ProseRows(rows: rows) }
                    } else {
                        ProseRows(rows: rows)
                    }
                case .code(let code, let language):
                    HighlightedCodeBlock(code: code, language: language, row: fileRow, index: index)
                case .table(let table): MarkdownTableView(table: table)
                case .rule: Divider()
                case .image(let path, let caption):
                    if let fileRow { InlineFileImage(path: path, caption: caption, row: fileRow) }
                case .remoteImage(let image): PanelRemoteImage(image: image)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
