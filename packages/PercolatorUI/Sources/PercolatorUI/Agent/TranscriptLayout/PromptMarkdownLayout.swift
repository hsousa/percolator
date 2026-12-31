import CoreGraphics
import CoreText
import Foundation

/// A prompt bubble's formatted text (#1712): `PromptMarkdown`'s blocks stacked under each other, everything relative to
/// where the bubble's text starts. A prompt of plain lines is one text. Code wraps in its box, with no header, Copy or
/// sideways scrolling: the bubble clamps, fades and hugs it like any other text.
struct PromptMarkdownLayout {
    /// Each `>` level's inset, its bar at the level's left edge.
    static let quoteInset = Double(ComposerMarkdownRestyle.quoteInset)
    /// Around a code block's text.
    static let codePadding = Double(Spacing.m)
    /// Above and below a code block, blank lines aside.
    static let codeSpacing = 6.0
    /// Between a list marker and its text, by the body size.
    static let markerGap = 0.45
    /// How far each space before a nested item's marker insets it, by the body size (a space itself is half as wide).
    static let indentStep = 0.5

    private(set) var texts: [PieceLayout.PlacedText] = []
    private(set) var height = 0.0
    /// The widest ink, code boxes' padding included: what the bubble hugs.
    private(set) var inkWidth = 0.0
    private var bars: [CGRect] = []
    private var codeBoxes: [(y: Double, height: Double)] = []

    /// What it reads as, its line structure kept.
    var string: String {
        var string = ""
        for (index, text) in texts.enumerated() {
            if index > 0 { string += texts[index - 1].role == .marker ? " " : "\n" }
            string += text.layout.string.string
        }
        return string.replacingOccurrences(of: AgentMarkdown.chipPad, with: "")
    }

    init(_ blocks: [PromptMarkdown.Block], width: Double, context: TranscriptLayoutContext) {
        let fonts = TranscriptFontsCache.fonts(bodySize: context.bodySize)
        let lineSpacing = TranscriptType.lineSpacing(bodySize: context.bodySize)
        let blankLine = CTFontGetAscent(fonts.body) + CTFontGetDescent(fonts.body) + CTFontGetLeading(fonts.body)
        var previous: PromptMarkdown.Block?
        /// The bars of the quote above, by level.
        var open: [Int] = []
        for (index, block) in blocks.enumerated() {
            if let previous { height += previous.isCode || block.isCode ? Self.codeSpacing : lineSpacing }
            let top = height
            let inset = min(Double(block.quoteDepth) * Self.quoteInset, width / 2)
            switch block.kind {
            case .code(let language):
                addCode(block.text, language: language, width: width, context: context)
            case .item(let marker, let indent):
                let x = inset + min(Double(indent) * Self.indentStep * context.bodySize, width / 4)
                addItem(marker, block, x: x, width: width, fonts: fonts, lineSpacing: lineSpacing)
            case .text:
                let text = TextLayout(Self.attributed(block, fonts: fonts), x: 0, width: max(width - inset, 1), lineSpacing: lineSpacing)
                add(text, at: CGPoint(x: inset, y: top))
                // A blank line at the end has no line of its own; after the last typed line it shows nothing.
                let isLast = index == blocks.count - 1 && block.quoteDepth == 0
                if !isLast, block.endsBlank { height += (text.lines.isEmpty ? 0 : lineSpacing) + blankLine }
            }
            open.removeLast(max(open.count - block.quoteDepth, 0))
            for bar in open { bars[bar].size.height = height - bars[bar].minY }
            for level in open.count..<block.quoteDepth {
                open.append(bars.count)
                bars.append(CGRect(x: min(Double(level) * Self.quoteInset, width / 2), y: top, width: ThinkingLayout.barWidth,
                                   height: height - top))
            }
            previous = block
        }
    }

    private mutating func add(_ layout: TextLayout, at origin: CGPoint, role: PieceLayout.Role = .body) {
        if layout.length > 0 { texts.append(.init(layout: layout, origin: origin, role: role)) }
        height = max(height, origin.y + layout.height)
        inkWidth = max(inkWidth, origin.x + PromptLayout.inkWidth(layout))
    }

    /// The marker before its text, on the baseline of the text's first line.
    private mutating func addItem(_ marker: String, _ block: PromptMarkdown.Block, x: Double, width: Double, fonts: TranscriptFonts,
                                  lineSpacing: Double) {
        let label = TextLayout(TranscriptText.plain(marker, font: fonts.marker), x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let textX = x + PromptLayout.inkWidth(label) + Self.markerGap * fonts.bodySize
        let text = TextLayout(Self.attributed(block, fonts: fonts), x: 0, width: max(width - textX, 1), lineSpacing: lineSpacing)
        let labelBaseline = label.lines.first?.origin.y ?? 0, baseline = text.lines.first?.origin.y ?? labelBaseline
        let top = height + max(labelBaseline - baseline, 0)
        add(label, at: CGPoint(x: x, y: top + baseline - labelBaseline), role: .marker)
        add(text, at: CGPoint(x: textX, y: top))
    }

    private mutating func addCode(_ code: String, language: String?, width: Double, context: TranscriptLayoutContext) {
        let font = TranscriptFonts.monospaced(size: TranscriptType.codeSize(bodySize: context.bodySize))
        let spans = language != nil && code.utf16.count <= HighlightedText.maxHighlightedLength
            ? CodeSpanCache.shared.spans(code, language: language) : []
        let text = TextLayout(DiffLayout.attributed(code.isEmpty ? " " : code, spans: spans, font: font), x: 0,
                              width: max(width - 2 * Self.codePadding, 1), lineSpacing: CodeBlockMetrics.lineSpacing)
        let top = height
        add(text, at: CGPoint(x: Self.codePadding, y: top + Self.codePadding))
        height += Self.codePadding
        inkWidth = max(inkWidth, PromptLayout.inkWidth(text) + 2 * Self.codePadding)
        codeBoxes.append((top, height - top))
    }

    /// The code boxes, each `width` wide, and the quote bars, moved by `offset`.
    func decorations(width: Double, offset: CGPoint = .zero, context: TranscriptLayoutContext) -> [PieceLayout.Decoration] {
        let frame = ContentBlockFrame(context: context)
        return codeBoxes.flatMap { box in
            let rect = CGRect(x: offset.x, y: offset.y + box.y, width: width, height: box.height)
            return [frame.fill(rect), frame.border(rect)]
        } + bars.map { .thoughtBar($0.offsetBy(dx: offset.x, dy: offset.y)) }
    }

    func texts(offset: CGPoint) -> [PieceLayout.PlacedText] {
        texts.map { .init(layout: $0.layout, origin: CGPoint(x: $0.origin.x + offset.x, y: $0.origin.y + offset.y), role: $0.role) }
    }

    // MARK: Runs

    /// A block's spans: body prose (a quote's secondary), headings bold at body size, code spans as chips, attachment tokens
    /// as medium-weight accent runs on a wash, command candidates marked for the painter.
    static func attributed(_ block: PromptMarkdown.Block, fonts: TranscriptFonts) -> NSAttributedString {
        let role: TextRole = block.quoteDepth > 0 ? .secondary : .primary
        let out = NSMutableAttributedString()
        for span in block.spans {
            let run: NSMutableAttributedString
            switch span.kind {
            case .code:
                run = Self.run(AgentMarkdown.chipPad + span.text + AgentMarkdown.chipPad, fonts.code, span.style, .code)
                run.addAttribute(.transcriptChip, value: true, range: NSRange(location: 0, length: run.length))
            case .token:
                run = Self.run(span.text, TranscriptFonts.weighted(size: fonts.bodySize, weight: 0.23), [], .link)
                run.addAttribute(.transcriptToken, value: true, range: NSRange(location: 0, length: run.length))
            case .command(let mark):
                run = Self.run(span.text, fonts.body, span.style, role)
                run.addAttribute(.transcriptCommand, value: mark, range: NSRange(location: 0, length: run.length))
            case .text:
                run = Self.run(span.text, fonts.body, span.style, role)
            }
            out.append(run)
        }
        return out
    }

    private static func run(_ text: String, _ font: CTFont, _ style: ComposerMarkdownStyle.Style, _ role: TextRole) -> NSMutableAttributedString {
        var traits: CTFontSymbolicTraits = []
        if !style.isDisjoint(with: [.strong, .heading]) { traits.insert(.traitBold) }
        if style.contains(.emphasis) { traits.insert(.traitItalic) }
        let run = NSMutableAttributedString(attributedString: TranscriptText.plain(
            text, font: traits.isEmpty ? font : TranscriptFonts.traits(font, traits), role: role))
        if style.contains(.strike) { run.addAttribute(.transcriptStrike, value: true, range: NSRange(location: 0, length: run.length)) }
        return run
    }
}

private extension PromptMarkdown.Block {
    var isCode: Bool { if case .code = kind { true } else { false } }
    /// Its last line is blank.
    var endsBlank: Bool { spans.isEmpty || spans.last?.text.last?.isNewline == true }
}
