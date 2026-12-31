import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol
import Synchronization

/// Laid-out pieces shared by one agent's rows (ADR 0014, #731: cache per block, not per row): a reply that grows lays out
/// only its new pieces, and a finished one never again at the same width. Thread-safe: builders fill it off main.
final class TranscriptPieceCache: Sendable {
    /// What a piece is laid out from.
    enum Source: Hashable, Sendable {
        case prose(ProseRow)
        /// A subagent's task prompt's prose (#1279): its text secondary.
        case secondaryProse(ProseRow)
        case code(String, language: String?, highlighted: Bool, variant: CodeBlockVariant)
        case table(MarkdownTableModel)
    }

    struct Key: Hashable, Sendable {
        let source: Source
        let width: Double
        let bodySize: Double
        let style: TranscriptStyle
    }

    /// A streaming reply's blocks (`StreamingMarkdown`) and whether its last block is a code block whose fence closed.
    struct StreamedBlocks: Sendable {
        let blocks: [AgentMarkdownBlock]
        let endsAfterClosedFence: Bool
    }

    /// One streaming reply's parser: two versions of a row may build at once.
    private final class Stream: Sendable {
        let parser = Mutex(StreamingMarkdown())
    }

    private struct State {
        var pieces: [Key: PieceLayout] = [:]
        var builds = 0
        /// Streaming replies' parsers by row id. A stale streaming build after its reply finished may add one back: the
        /// next `retainStreams` drops it (the finished layout names none).
        var streams: [String: Stream] = [:]
    }

    private let state = Mutex(State())

    /// Pieces laid out (misses) so far.
    var builds: Int { state.withLock { $0.builds } }
    var count: Int { state.withLock { $0.pieces.count } }

    /// `key`'s piece, laid out by `make` on a miss (outside the lock: two builders may both lay out one key).
    func piece(_ key: Key, make: () -> PieceLayout) -> PieceLayout {
        if let hit = state.withLock({ $0.pieces[key] }) { return hit }
        let piece = make()
        state.withLock {
            $0.pieces[key] = piece
            $0.builds += 1
        }
        return piece
    }

    func contains(_ key: Key) -> Bool { state.withLock { $0.pieces[key] != nil } }

    /// Drops every piece but `keys`, and the parsers of streaming replies but `rows`'.
    func retain(_ keys: Set<Key>, rows: Set<String>) {
        state.withLock { state in
            state.pieces = state.pieces.filter { keys.contains($0.key) }
            state.streams = state.streams.filter { rows.contains($0.key) }
        }
    }

    /// Drops the parsers of streaming replies but `rows`'.
    func retainStreams(_ rows: Set<String>) {
        state.withLock { state in state.streams = state.streams.filter { rows.contains($0.key) } }
    }

    /// Streaming reply `id`'s blocks at `text`, parsed incrementally (#738): only the tail after its last block boundary
    /// is parsed per call. Its streamed blocks of the complete text equal the finished parse (`StreamingMarkdown`).
    func streamingBlocks(id: String, text: String) -> StreamedBlocks {
        let stream = state.withLock { state in
            if let stream = state.streams[id] { return stream }
            let stream = Stream()
            state.streams[id] = stream
            return stream
        }
        func parse(_ parser: StreamingMarkdown) -> StreamedBlocks {
            StreamedBlocks(blocks: parser.blocks(for: text), endsAfterClosedFence: parser.endsAfterClosedFence)
        }
        // A stale build of an older version parses on its own: the shared parser stays with the newest text.
        let shared = stream.parser.withLock { parser -> StreamedBlocks? in parser.isAhead(of: text) ? nil : parse(parser) }
        return shared ?? parse(StreamingMarkdown())
    }

    /// Reply `id` finished: its parser goes.
    func endStream(id: String) {
        state.withLock { state in _ = state.streams.removeValue(forKey: id) }
    }

    /// Parsers kept.
    var streamCount: Int { state.withLock { $0.streams.count } }

    /// UTF-8 length of the tail reply `id`'s parser last parsed; nil without a parser.
    func lastTailLength(of id: String) -> Int? {
        guard let stream = state.withLock({ $0.streams[id] }) else { return nil }
        return stream.parser.withLock { $0.lastTailLength }
    }
}

/// Row -> layout (ADR 0014), off main. Every row kind is drawn (#742).
enum TranscriptLayoutBuilder {
    static func layout(_ row: TranscriptRow, version: Int, context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                       markdown: MarkdownBlockCache = .shared) -> RowLayout {
        var layout = make(row, version: version, context: context, pieces: pieces, markdown: markdown)
        layout.resizeSide = TranscriptResizeSteps.side(of: row, in: context)
        layout.stretches = TranscriptResizeSteps.stretches(layout)
        return layout
    }

    private static func make(_ row: TranscriptRow, version: Int, context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                             markdown: MarkdownBlockCache) -> RowLayout {
        switch row {
        case .text(let id, let text, let isStreaming, _, _):
            reply(id: id, text: text, isStreaming: isStreaming, version: version, context: context, pieces: pieces,
                  markdown: markdown)
        case .thinking(let id, let text, let isStreaming):
            ThinkingLayout.make(id: id, text: text, isStreaming: isStreaming, version: version, context: context)
        // A subagent's task prompt (inside its block, or the task detail's first row with its parent call): Markdown.
        case .prompt(let message) where context.nested || message.parentToolUseID != nil:
            subagentPrompt(message, id: row.id, version: version, context: context, pieces: pieces, markdown: markdown)
        case .prompt(let message):
            PromptLayout.make(id: row.id, message: message, version: version, context: context)
        // Edit, Cancel and Send now live in its action strip: the table overlay's (#739).
        case .sending(let message):
            PromptLayout.make(id: row.id, message: message, sending: true, version: version, context: context)
        case .queued(let prompt, let paused):
            PromptLayout.queued(prompt, paused: paused, rowID: row.id, version: version, context: context)
        case .quickReply(let id, let text):
            quickReply(id: id, text: text, version: version, context: context, pieces: pieces, markdown: markdown)
        case .turn(let id, let result, let at):
            StatusRowLayout.turn(id: id, result: result, at: at, version: version, context: context)
        case .turnFold(let fold): StatusRowLayout.turnFold(fold, version: version, context: context)
        case .turnGallery(let gallery): TurnGalleryLayout.make(gallery, version: version, context: context)
        case .exit(let id, let exit):
            StatusRowLayout.exit(id: id, title: ExitRowText.title(exit), message: exit.message, version: version,
                                 context: context)
        case .agentExit(let exit):
            StatusRowLayout.exit(id: row.id, title: ExitRowText.title(exit), message: exit.message, version: version,
                                 context: context)
        case .agentNotice(let id, let notice):
            if let landing = notice.landing, let card = LandingCard(landing) {
                LandingCardLayout.make(id: id, landing: landing, card: card, version: version, context: context)
            } else {
                StatusRowLayout.notice(id: id, notice: notice, version: version, context: context)
            }
        case .activity(let activity):
            StatusRowLayout.activity(activity, version: version, context: context)
        case .notice(let id, let value): CardRowLayout.notice(id: id, value: value, version: version, context: context)
        case .tool(let tool): ToolLayout.make(tool, version: version, context: context, pieces: pieces, markdown: markdown)
        case .toolGroup(let group): ToolLayout.group(group, version: version, context: context, pieces: pieces, markdown: markdown)
        case .todos(let card): TodoCardLayout.make(card, version: version, context: context)
        // A live hosted card (`TranscriptHostedCell`): nothing drawn, its height is the card's.
        case .pendingQuestion(let pending):
            ToolLayout.Build(top: 0).row(id: pending.id, version: version, context: context, height: 0)
        }
    }

    /// A subagent's task prompt (`SubagentPrompt`, #1279): an agent wrote it, so its Markdown is laid out as a reply's, its
    /// prose secondary; no bubble, clamp or sweep. Its first region names the prompt.
    private static func subagentPrompt(_ message: UserMessage, id: String, version: Int, context: TranscriptLayoutContext,
                                       pieces: TranscriptPieceCache, markdown: MarkdownBlockCache) -> RowLayout {
        var row = reply(id: id, text: message.text, isStreaming: false, version: version, context: context, pieces: pieces,
                        markdown: markdown, secondary: true, firstRegionID: "subagent-prompt-\(message.id)")
        row.sweepsIn = false
        return row
    }

    /// A quick reply (`QuickReplyView`, #1512): a reply's Markdown, its prose secondary, under a small label.
    private static func quickReply(id: String, text: String, version: Int, context: TranscriptLayoutContext,
                                   pieces: TranscriptPieceCache, markdown: MarkdownBlockCache) -> RowLayout {
        var row = reply(id: id, text: text, isStreaming: false, version: version, context: context, pieces: pieces,
                        markdown: markdown, secondary: true, label: QuickReplyView.label)
        row.sweepsIn = false
        // Read (or loaded) it just stands: it already faded in while it waited.
        row.fadesIn = id.hasPrefix(TranscriptRow.queuedQuickReplyPrefix)
        return row
    }

    /// An agent reply: its blocks `Spacing.m` apart (`AgentMarkdownBlocks`), no vertical insets: the host spaces rows (`TranscriptGap`).
    /// `secondary`: its prose in the secondary style (a subagent's task prompt); `firstRegionID` names its first region;
    /// `label`: a caption over the blocks, outside what copying the row takes.
    private static func reply(id: String, text: String, isStreaming: Bool, version: Int, context: TranscriptLayoutContext,
                              pieces: TranscriptPieceCache, markdown: MarkdownBlockCache, secondary: Bool = false,
                              firstRegionID: String? = nil, label: String? = nil) -> RowLayout {
        // A streaming reply's text changes every chunk: its parses would flood the shared cache (#553). Its parser (#738)
        // parses only the tail after its last block boundary, its unfinished end closed as the streaming render closes it.
        let blocks: [AgentMarkdownBlock]
        var endsAfterClosedFence = false
        if isStreaming {
            let streamed = pieces.streamingBlocks(id: id, text: text)
            blocks = streamed.blocks
            endsAfterClosedFence = streamed.endsAfterClosedFence
        } else {
            pieces.endStream(id: id)
            blocks = markdown.cached(text, linkingFiles: context.linkingFiles)
                ?? markdown.parse(text, linkingFiles: context.linkingFiles)
        }
        var y = 0.0
        var placed: [RowLayout.PlacedPiece] = []
        var keys: [TranscriptPieceCache.Key] = []
        // A reply reads as regions in block order (#741): one per prose row (paragraph run, list item, quote, as
        // `ProseRow`s), a code block's label and code, a table's rows, a file image.
        var regions: [AccessibleRegion] = []
        var folds: [Fold] = []
        func cached(_ source: TranscriptPieceCache.Source, width: Double? = nil, make: () -> PieceLayout) -> PieceLayout {
            let key = TranscriptPieceCache.Key(source: source, width: width ?? context.width, bodySize: context.bodySize,
                                                style: context.style)
            keys.append(key)
            return pieces.piece(key, make: make)
        }
        if let label {
            let font = TranscriptFonts.system(size: TranscriptType.size(.caption, bodySize: context.bodySize))
            let line = TextLayout(TranscriptText.plain(label, font: font, role: .secondary), x: 0, width: context.width, lineSpacing: 0)
            placed.append(.init(layout: PieceLayout(texts: [.init(layout: line, origin: .zero, role: .chrome)], quoteBar: nil, height: line.height),
                                origin: .zero, quoteBarAbove: 0))
            regions.append(AccessibleRegion(id: "label-\(id)", rect: CGRect(x: 0, y: 0, width: context.width, height: line.height), text: label))
            y = line.height + Double(Spacing.xs)
        }
        for (blockIndex, block) in blocks.enumerated() {
            if blockIndex > 0 { y += Double(Spacing.m) }
            switch block {
            case .prose(let rows):
                let first = placed.count
                for index in rows.indices {
                    let space = ProseRows.space(above: index, in: rows, bodySize: context.bodySize)
                    y += space
                    let source: TranscriptPieceCache.Source = secondary ? .secondaryProse(rows[index]) : .prose(rows[index])
                    let piece = cached(source) { ProsePieceLayout.make(rows[index], context: context, secondary: secondary) }
                    placed.append(.init(layout: piece, origin: CGPoint(x: 0, y: y),
                                        quoteBarAbove: ProseRows.barJoinsAbove(index, in: rows) ? space : 0))
                    y += piece.height
                }
                for placedRow in placed[first...] {
                    regions.append(AccessibleRegion(id: nil, rect: CGRect(x: 0, y: placedRow.origin.y, width: context.width,
                                                                          height: placedRow.layout.height),
                                                    text: RowLayout.text(of: [placedRow])))
                }
            case .code(let code, let language):
                // A streaming reply's last code block is still being written: plain (no parse per chunk) until its
                // fence's closing line ends, then highlighted once: later chunks and the finished reply reuse that piece.
                let highlights = !isStreaming || blockIndex < blocks.count - 1 || endsAfterClosedFence
                // Every state of the block (Wrap, Preview, #859) is laid out: the row's folds pick the one that shows.
                let stack = CodeBlockStack.make(code: code, language: language, row: id, block: blockIndex, top: y,
                                                context: context, highlights: highlights) { source, width, make in
                    cached(source, width: width, make: make)
                }
                placed += stack.pieces
                folds += stack.folds
                regions += stack.regions
                y += stack.height
            case .table(let table):
                let piece = cached(.table(table)) { TableLayout.make(table, context: context).piece }
                placed.append(.init(layout: piece, origin: CGPoint(x: 0, y: y), quoteBarAbove: 0))
                regions += TableLayout.rowRegions(in: piece, table: table).map { $0.offsetBy(dy: y) }
                y += piece.height
            case .rule:
                let piece = PieceLayout(texts: [], quoteBar: nil, height: ruleThickness,
                                        decorations: [.rule(CGRect(x: 0, y: 0, width: context.width, height: ruleThickness))])
                placed.append(.init(layout: piece, origin: CGPoint(x: 0, y: y), quoteBarAbove: 0))
                y += piece.height
            // Only a panel's text has them.
            case .remoteImage: break
            case .image(let path, let caption):
                let height = InlineImageMetrics.thumbnailHeight
                let slot = InlineImageSlot(rect: CGRect(x: 0, y: 0, width: context.width, height: height), path: path,
                                           caption: caption)
                let piece = PieceLayout(texts: [], quoteBar: nil, height: height, decorations: [.image(slot)])
                placed.append(.init(layout: piece, origin: CGPoint(x: 0, y: y), quoteBarAbove: 0))
                regions.append(AccessibleRegion(id: nil, rect: CGRect(x: 0, y: y, width: context.width, height: height),
                                                text: slot.name, kind: .image(slot)))
                y += height
            }
        }
        if let firstRegionID, let first = regions.first { regions[0] = first.withID(firstRegionID) }
        var row = RowLayout(id: id, version: version, context: context, pieces: placed,
                            height: y, pieceKeys: keys, regions: regions)
        row.folds = folds
        if isStreaming { row.streams = [id] }
        row.sweepsIn = true
        return row
    }

    /// A thematic break's line (`Divider`'s thickness).
    static let ruleThickness = 1.0
}

/// A thought (`ThinkingLine`): its `Thinking…`/`Thought` label and, when it has text, a chevron (together the toggle)
/// and the thought under them (inline Markdown drawn, `ThoughtText.styled`), indented behind a 2 pt bar, wrapped
/// at the row's width. Both states laid out: collapsed is the label alone. A thought of only headlines
/// (#1291) is those, wrapped at the row's width, in the label's place: nothing to expand. Outside a group or subagent
/// it has a tile like every other work row, its words where their titles start.
enum ThinkingLayout {
    static let barWidth = 2.0
    /// A brief thought's one region (#1291): a reveal of the thought inside a group scrolls to it.
    static func regionID(_ id: String) -> String { "thought-\(id)" }

    static func make(id: String, text: String, isStreaming: Bool, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let labelSize = TranscriptType.thinkingLabelSize(bodySize: context.bodySize)
        let labelFont = TranscriptFonts.system(size: labelSize)
        // A top-level thought is a line (`LineGeometry`): its mark centred on its first line; `x` is where its words start.
        let geometry = LineGeometry(context: context)
        let x = context.nested ? 0 : geometry.textX
        func lead(_ text: TextLayout) -> (y: Double, height: Double, tile: [PieceLayout.Decoration]) {
            guard !context.nested else { return (0, text.height, []) }
            let line = text.lines.first.map { $0.bottom - $0.top } ?? text.height
            let y = geometry.textTop(lineHeight: line)
            return (y, max(y + text.height, geometry.slot), [geometry.mark("brain", midY: y + line / 2)])
        }
        // A brief thought (#1291: headlines, Claude's summaries once ended) is its words in the label's place, no toggle.
        if ThoughtText.showsWords(text, isStreaming: isStreaming) {
            let shown = ThoughtText.headlines(text).map(ThoughtText.line) ?? text
            let string = thoughtString(ThoughtText.styled(shown), size: labelSize)
            let words = string.string
            let line = TextLayout(string, x: 0, width: max(context.width - x, 1), lineSpacing: 0)
            let placed = lead(line)
            let piece = PieceLayout(texts: [.init(layout: line, origin: CGPoint(x: x, y: placed.y), role: .chrome)], quoteBar: nil,
                                    height: placed.height, decorations: placed.tile)
            return RowLayout(id: id, version: version, context: context,
                             pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: 0), quoteBarAbove: 0)],
                             height: placed.height,
                             regions: [AccessibleRegion(id: regionID(id), rect: CGRect(x: 0, y: 0, width: context.width,
                                                                                    height: placed.height), text: words)])
        }
        let labelString = isStreaming
            ? String(localized: "Thinking…", bundle: .module) : String(localized: "Thought", bundle: .module)
        let label = TextLayout(TranscriptText.plain(labelString, font: labelFont, role: .secondary), x: 0,
                               width: .greatestFiniteMagnitude, lineSpacing: 0)
        let labelWidth = label.lines.first?.width ?? 0
        let placed = lead(label)
        guard !text.isEmpty else {
            let piece = PieceLayout(texts: [.init(layout: label, origin: CGPoint(x: x, y: placed.y), role: .chrome)], quoteBar: nil,
                                    height: placed.height, decorations: placed.tile)
            return RowLayout(id: id, version: version, context: context,
                             pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: 0), quoteBarAbove: 0)],
                             height: placed.height)
        }
        let chevronSize = TranscriptType.thinkingChevronSize(bodySize: context.bodySize)
        let chevron = CGRect(x: x + labelWidth + Double(Spacing.s), y: placed.y + (label.height - chevronSize) / 2,
                             width: chevronSize, height: chevronSize)
        let labelPiece = PieceLayout(texts: [.init(layout: label, origin: CGPoint(x: x, y: placed.y), role: .chrome)],
                                     quoteBar: nil, height: placed.height, decorations: placed.tile + [.chevron(chevron)])
        // The expanded thought hangs under its words, its bar under the middle of the tile.
        let indent = context.nested ? Double(Spacing.l) : x
        let barX = context.nested ? 0 : (geometry.slot - barWidth) / 2
        let styled = ThoughtText.styled(text)
        let thought = TextLayout(thoughtString(styled, size: TranscriptType.thinkingSize(bodySize: context.bodySize)), x: 0,
                                 width: context.width - indent, lineSpacing: TranscriptType.thinkingLineSpacing)
        let shown = thought.string.string
        let body = PieceLayout(texts: [.init(layout: thought, origin: CGPoint(x: indent, y: 0), role: .body)], quoteBar: nil,
                               height: thought.height,
                               decorations: [.thoughtBar(CGRect(x: barX, y: 0, width: barWidth, height: thought.height))])
        let bodyY = placed.height + Double(Spacing.s)
        let toggle = CGRect(x: 0, y: 0, width: chevron.maxX, height: max(placed.height, chevron.maxY))
        // As `ThinkingLine`: the label a disclosure button, the thought its own text while expanded.
        let regions = [
            AccessibleRegion(id: nil, rect: toggle, text: labelString, kind: .toggle),
            AccessibleRegion(id: nil, rect: CGRect(x: indent, y: bodyY, width: context.width - indent, height: thought.height),
                             text: shown, expandedOnly: true),
        ]
        return RowLayout(
            id: id, version: version, context: context,
            pieces: [.init(layout: labelPiece, origin: CGPoint(x: 0, y: 0), quoteBarAbove: 0),
                     .init(layout: body, origin: CGPoint(x: 0, y: bodyY), quoteBarAbove: 0, expandedOnly: true)],
            height: bodyY + thought.height, collapsedHeight: placed.height, toggle: toggle,
            regions: regions
        )
    }

    /// The thought's runs in the thought's size, secondary: strong bold, emphasis italic, code monospaced (the colour
    /// stays the thought's, as `ThinkingLine` draws it).
    static func thoughtString(_ styled: AttributedString, size: Double) -> NSAttributedString {
        let base = TranscriptFonts.system(size: size)
        let out = NSMutableAttributedString()
        for run in styled.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = intent.contains(.code) ? TranscriptFonts.monospaced(size: size) : base
            let traits: CTFontSymbolicTraits = [intent.contains(.stronglyEmphasized) ? .traitBold : [],
                                                intent.contains(.emphasized) ? .traitItalic : []]
            if !traits.isEmpty { font = TranscriptFonts.traits(font, traits) }
            out.append(TranscriptText.plain(String(styled[run.range].characters), font: font, role: .secondary))
        }
        return out
    }
}

/// One prose row (ADR 0010's `ProseRow`) as a piece: its text at `textX` with every wrapped line under it, its marker
/// trailing-aligned in the marker column on the text's first baseline, its quote bar. Widths scale as `ProseRows` does.
enum ProsePieceLayout {
    static func make(_ row: ProseRow, context: TranscriptLayoutContext, secondary: Bool = false) -> PieceLayout {
        let fonts = TranscriptFontsCache.fonts(bodySize: context.bodySize)
        let scale = ProseRows.scale(bodySize: context.bodySize)
        let textX = row.textX * scale
        let column = min(context.width, TranscriptType.proseWidth(bodySize: context.bodySize))
        let role: TextRole = row.quoteBar == nil && !secondary ? .primary : .secondary
        let text = TextLayout(TranscriptText.attributed(row.text, fonts: fonts, role: role), x: 0, width: column - textX,
                              lineSpacing: TranscriptType.lineSpacing(bodySize: context.bodySize))
        let textAscent = text.lines.first?.ascent ?? 0
        var texts: [PieceLayout.PlacedText] = []
        var textTop = 0.0
        var height = text.height
        if let marker = row.marker {
            let layout = TextLayout(TranscriptText.plain(marker, font: fonts.marker, role: .secondary), x: 0,
                                    width: .greatestFiniteMagnitude, lineSpacing: 0)
            let line = layout.lines.first
            let markerAscent = line?.ascent ?? 0
            textTop = max(0, markerAscent - textAscent)
            let right = (row.leading + row.markerColumn - AgentMarkdown.markerGap) * scale
            let origin = CGPoint(x: right - (line?.width ?? 0), y: textTop + textAscent - markerAscent)
            texts.append(.init(layout: layout, origin: origin, role: .marker))
            height = max(textTop + text.height, origin.y + layout.height)
        }
        texts.insert(.init(layout: text, origin: CGPoint(x: textX, y: textTop), role: .body), at: 0)
        let bar = row.quoteBar.map { CGRect(x: $0 * scale, y: 0, width: AgentMarkdown.quoteBarWidth, height: height) }
        return PieceLayout(texts: texts, quoteBar: bar, height: height)
    }
}

/// Fonts per body size, made once (a body size changes only with Dynamic Type).
enum TranscriptFontsCache {
    private static let fontsBySize = Mutex<[Double: TranscriptFonts]>([:])

    static func fonts(bodySize: Double) -> TranscriptFonts {
        if let hit = fontsBySize.withLock({ $0[bodySize] }) { return hit }
        let fonts = TranscriptFonts.make(bodySize: bodySize)
        fontsBySize.withLock { $0[bodySize] = fonts }
        return fonts
    }
}
