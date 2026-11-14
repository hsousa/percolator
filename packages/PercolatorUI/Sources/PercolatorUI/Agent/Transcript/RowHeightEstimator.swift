import Foundation
import PercolatorProtocol

/// A cheap height guess for a row that has not been measured yet, so the table's scroll bar and offsets are close
/// before cells are laid out. Shared code has no font metrics, so these are tuned constants for the body font.
enum RowHeightEstimator {
    /// Body text line height, points.
    static let lineHeight = 20.0
    /// One line of agent Markdown prose: a body line plus its line spacing.
    static let markdownLineHeight = 16.0 + AgentMarkdown.lineSpacing
    /// Average glyph advance of proportional body text, points.
    static let averageCharWidth = 7.5
    /// Monospaced code advance, points.
    static let codeCharWidth = 7.8
    static let codeLineHeight = 17.0
    /// One markdown table row (cell padding included).
    static let tableRowHeight = 26.0
    /// Vertical insets every row gets (top and bottom together).
    static let rowInsets = 12.0
    /// Gap between paragraphs.
    static let paragraphSpacing = 8.0
    /// Extra space a fenced code block adds around its lines.
    static let codeBlockPadding = 16.0
    /// A collapsed tool line, a turn footer, and similar single-line rows (insets included).
    static let toolLineHeight = 30.0
    static let turnFooterHeight = 28.0
    static let loadEarlierHeight = 44.0
    static let bottomHeight = 1.0
    /// A collapsed `ThinkingLine` (one callout line, insets included), as a transcript cell measures it.
    static let thinkingLineHeight = 27.0
    /// The glyph and its gap before an agent notice's text (`AgentNoticeRow`).
    static let agentNoticeGlyphWidth = 22.0
    /// Horizontal padding a row's content loses inside its column: `Spacing.xxl` each side (`TranscriptCellContent`).
    static let horizontalPadding = 48.0
    /// One line of plain body text (a prompt), as a transcript cell measures it.
    static let plainLineHeight = 16.0
    /// The "Queued" caption line under a queued prompt's bubble (`QueuedPromptView`), spacing included.
    static let queuedCaptionHeight = 17.0
    static let minimumWidth = 120.0
    /// Stands in for a width that is NaN or infinite.
    static let defaultWidth = 700.0
    /// Cap on estimated lines for one expanded body, mirroring a bounded code block.
    static let maxBodyLines = 40

    /// The action strip under a top-level prompt or reply: macOS only (elsewhere the actions are a context menu).
    static var messageStrip: Double {
        #if os(macOS)
        MessageActions.stripHeight
        #else
        0
        #endif
    }

    /// Top-level prompts, replies and queued prompts include the action strip (`messageStrip`): the estimator only sees top-level items.
    static func height(for item: TranscriptItem, width: Double) -> Double {
        height(for: item, contentWidth: contentWidth(forColumn: width))
    }

    /// The width a row's content wraps at in a column `width` wide: every column at least as wide as the conversation
    /// column gives the same one, so an estimate keyed by it survives those width changes.
    static func contentWidth(forColumn width: Double) -> Double {
        // A cell's content is capped at the conversation column (`TranscriptCellContent`), its padding inside it.
        let usable = min(width.isFinite ? width : defaultWidth, Double(ContentWidth.conversation))
        return max(usable - horizontalPadding, minimumWidth)
    }

    static func height(for item: TranscriptItem, contentWidth: Double) -> Double {
        switch item {
        case .loadEarlier: return loadEarlierHeight
        case .bottom: return bottomHeight
        case .row(let row): return height(for: row, contentWidth: contentWidth)
        }
    }

    private static func height(for row: TranscriptRow, contentWidth: Double) -> Double {
        switch row {
        case .prompt(let message):
            return rowInsets + promptContent(message.text, attachments: PromptAttachmentRow.items(message.attachments).count, contentWidth: contentWidth)
                + messageStrip
        case .queued(let prompt, _):
            return rowInsets + promptContent(prompt.text, attachments: PromptAttachmentRow.items(prompt.attachments).count, contentWidth: contentWidth)
                + queuedCaptionHeight + messageStrip
        case .text(_, let text, _, _, _):
            return rowInsets + markdown(text, width: contentWidth) + messageStrip
        case .thinking:
            return thinkingLineHeight
        case .tool(let tool):
            if let entries = AnsweredQuestions.entries(for: tool) { return answeredQuestions(entries, contentWidth: contentWidth) }
            var height = toolLineHeight
            if ToolSummary.opensExpanded(tool) { height += toolBody(tool) }
            return height
        case .turn:
            return turnFooterHeight
        case .exit(_, let exit):
            return rowInsets + lineHeight + (exit.message.map { codeBlock($0, width: contentWidth) } ?? 0)
        case .agentExit:
            return rowInsets + lineHeight * 2
        case .notice(_, let value):
            // Unrecognized output (`RawJSONTile`, captioned): its pretty-printed JSON by line, capped as the tile scrolls.
            let lines = value.prettyPrinted.split(separator: "\n", omittingEmptySubsequences: false).count
            return rowInsets + RawJSONTileMetrics.height(lines: lines, captioned: true)
        case .agentNotice(_, let notice):
            // Callout text beside a glyph, estimated with body line metrics: a slight overestimate on purpose (the cell
            // measures itself; too tall settles without a jump back up).
            return rowInsets + plainText(notice.text, width: contentWidth - agentNoticeGlyphWidth)
        }
    }

    /// A prompt row's content: the attachment row (if any), the spacing, and the bubble (only when there is text).
    private static func promptContent(_ text: String, attachments: Int, contentWidth: Double) -> Double {
        typealias Metrics = PromptBubbleMetrics
        let bubble = text.isEmpty ? 0 : promptBubble(text, contentWidth: contentWidth)
        let row = attachments > 0 ? Metrics.attachmentRowHeight : 0
        return bubble + row + (bubble > 0 && row > 0 ? Metrics.attachmentRowSpacing : 0)
    }

    /// A prompt's bubble (`PromptBlock`): its text at the bubble's width, clamped with the Show more row past the clamp.
    private static func promptBubble(_ text: String, contentWidth: Double) -> Double {
        typealias Metrics = PromptBubbleMetrics
        let textWidth = contentWidth * Metrics.widthFraction - 2 * Metrics.horizontalPadding
        let natural = plainText(text, width: textWidth)
        let overflows = natural > Metrics.clampHeight
        return 2 * Metrics.verticalPadding + min(natural, Metrics.clampHeight) + (overflows ? Metrics.toggleHeight : 0)
    }

    /// An answered question card (`AnsweredQuestionsBlock`), previews collapsed: the caption, then per entry its header,
    /// question, answer and notes as plain text beside the icon, and the preview disclosure line.
    private static func answeredQuestions(_ entries: [AnsweredQuestions.Entry], contentWidth: Double) -> Double {
        typealias Metrics = AnsweredQuestionsMetrics
        let width = contentWidth - Metrics.textInset
        return entries.reduce(rowInsets + Metrics.headerHeight) { height, entry in
            let answer = entry.answer
            let answerWidth = width - Metrics.answerIconWidth - Metrics.answerIconGap
            var lines = plainText(answer.question, width: width) + plainText(answer.answer, width: answerWidth)
            var parts = 2.0
            if entry.header != nil { lines += Metrics.entryHeaderHeight; parts += 1 }
            if let notes = answer.notes { lines += plainText("Notes: " + notes, width: width); parts += 1 }
            if answer.preview != nil { lines += Metrics.previewToggleHeight; parts += 1 }
            return height + Metrics.spacing + lines + (parts - 1) * Double(Spacing.xs)
        }
    }

    private static func toolBody(_ tool: ToolRow) -> Double {
        if let diff = EditDiff.lines(for: tool) {
            return Double(min(diff.count, maxBodyLines)) * codeLineHeight + codeBlockPadding
        }
        // Result pictures (a screenshot row opens expanded): each draws up to `maxContentHeight`, over the result text.
        guard let result = tool.result, let pictures = result.images, !pictures.isEmpty else {
            return codeBlockPadding
        }
        let text = min(Double(result.content.split(separator: "\n", omittingEmptySubsequences: false).count) * codeLineHeight,
                       ToolBodyMetrics.maxContentHeight)
        return Double(pictures.count) * ToolBodyMetrics.maxContentHeight + text
    }

    /// Markdown text: prose wraps by character count, table rows and fenced code count by line (code at
    /// `CodeBlockMetrics`, never wrapped). A paragraph's source
    /// lines join (soft breaks); a hard break, list item or heading starts a line. A gap goes between blocks (text after
    /// a blank line, a fence or a table), never between a block's lines or list items, as the renderer spaces its rows
    /// (`AgentMarkdown.rowGap`, `rowSpacing`). Indented rows wrap narrower: they only render taller. Erring tall pulls
    /// Jump to latest back up.
    static func markdown(_ text: String, width: Double) -> Double {
        let usable = max(width, minimumWidth)
        var prose = ProseLines(charsPerLine: max((usable / averageCharWidth).rounded(.down), 1))
        var height = 0.0
        var inFence = false
        var paragraphs = 0
        var inBlock = false
        /// The last prose line was a list item: a blank line then another item is a loose list, still one run.
        var inList = false
        var afterHeading = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inFence, !trimmed.isEmpty, !trimmed.hasPrefix("|"), !trimmed.hasPrefix("```"), !trimmed.hasPrefix("~~~"),
               TranscriptFileLinks.fileImages(inLine: trimmed) == 0 {
                let content = trimmed.drop { $0 == ">" || $0 == " " }
                let item = ProseLines.isListItem(content), heading = content.hasPrefix("#")
                prose.add(line)
                // A new block after a blank line (a loose list's next item is not), or without one: a heading, the
                // line after it, a list's first item.
                if inBlock ? (heading || afterHeading || (item && !inList)) : !(item && inList) { paragraphs += 1 }
                inBlock = true
                inList = item || (inList && line.first == " ")
                afterHeading = heading
                continue
            }
            height += prose.end()
            inBlock = false
            afterHeading = false
            if !trimmed.isEmpty { inList = false }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if !inFence { height += CodeBlockMetrics.headerHeight + 2 * CodeBlockMetrics.padding }
                inFence.toggle()
            } else if inFence {
                // `HighlightedCodeBlock` scrolls long lines sideways: one line each.
                height += CodeBlockMetrics.lineHeight
            } else if trimmed.hasPrefix("|") {
                height += tableRowHeight
            } else if case let images = TranscriptFileLinks.fileImages(inLine: trimmed), images > 0 {
                // Inline file images (#477) draw at a fixed thumbnail height, never measured from the picture.
                height += Double(images) * InlineImageMetrics.thumbnailHeight
                paragraphs += 1
            }
        }
        return height + prose.end() + Double(max(paragraphs - 1, 0)) * paragraphSpacing
    }

    /// Joins a prose block's source lines into rendered lines and counts their wrapped height.
    private struct ProseLines {
        let charsPerLine: Double
        /// Height of the lines finished since the last `end()`.
        private var height = 0.0
        /// Characters of the rendered line being joined, and whether the next source line continues it.
        private var pending = 0
        private var continues = false

        init(charsPerLine: Double) { self.charsPerLine = charsPerLine }

        /// Adds a non-blank source line: joined to the line being built, or starting the next one.
        mutating func add(_ line: Substring) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let content = trimmed.drop { $0 == ">" || $0 == " " }
            if continues, !Self.startsLine(content) {
                pending += 1 + content.count
            } else {
                finishLine()
                pending = content.count
            }
            continues = !(line.hasSuffix("  ") || trimmed.hasSuffix("\\") || content.hasPrefix("#"))
        }

        /// The height of everything added since the last call; the next source line starts afresh.
        mutating func end() -> Double {
            finishLine()
            defer { height = 0 }
            return height
        }

        private mutating func finishLine() {
            if pending > 0 { height += (Double(pending) / charsPerLine).rounded(.up) * markdownLineHeight }
            pending = 0
            continues = false
        }

        /// A list item or heading: its own line, never joined to the line above.
        static func startsLine(_ content: Substring) -> Bool {
            content.hasPrefix("#") || isListItem(content)
        }

        static func isListItem(_ content: Substring) -> Bool {
            if let first = content.first, "-*+".contains(first), content.dropFirst().first == " " { return true }
            let digits = content.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, digits.count <= 9 else { return false }
            let rest = content.dropFirst(digits.count)
            return (rest.first == "." || rest.first == ")") && rest.dropFirst().first == " "
        }
    }

    /// Plain text (a prompt, shown verbatim): every line, blank ones included, wraps by character count; no paragraph
    /// gaps, fences or tables.
    static func plainText(_ text: String, width: Double) -> Double {
        let charsPerLine = max((max(width, minimumWidth) / averageCharWidth).rounded(.down), 1)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0.0) { $0 + max((Double($1.count) / charsPerLine).rounded(.up), 1) }
        return lines * plainLineHeight
    }

    private static func codeBlock(_ text: String, width: Double) -> Double {
        let charsPerLine = max((max(width, minimumWidth) / codeCharWidth).rounded(.down), 1)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0.0) { $0 + max((Double($1.count) / charsPerLine).rounded(.up), 1) }
        return min(lines, Double(maxBodyLines)) * codeLineHeight + codeBlockPadding
    }
}
