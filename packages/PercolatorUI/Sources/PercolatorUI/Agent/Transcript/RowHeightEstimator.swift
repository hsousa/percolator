import Foundation
import PercolatorProtocol

/// A cheap height guess for a row that has not been measured yet, so the table's scroll bar and offsets are close
/// before cells are laid out. Shared code has no font metrics, so these are tuned constants for the body font.
enum RowHeightEstimator {
    /// Body text line height, points.
    static let lineHeight = 20.0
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
    static let thinkingLineHeight = 30.0
    static let noticeHeight = 44.0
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
        case .notice:
            return noticeHeight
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

    /// Markdown text: paragraphs wrap by character count, table rows and fenced code count by line.
    static func markdown(_ text: String, width: Double) -> Double {
        let usable = max(width, minimumWidth)
        let charsPerLine = max((usable / averageCharWidth).rounded(.down), 1)
        let codeCharsPerLine = max((usable / codeCharWidth).rounded(.down), 1)
        var height = 0.0
        var inFence = false
        var paragraphs = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if !inFence { height += codeBlockPadding }
                inFence.toggle()
                continue
            }
            if inFence {
                height += max((Double(line.count) / codeCharsPerLine).rounded(.up), 1) * codeLineHeight
            } else if trimmed.hasPrefix("|") {
                height += tableRowHeight
            } else if case let images = TranscriptFileLinks.fileImages(inLine: trimmed), images > 0 {
                // Inline file images (#477) draw at a fixed thumbnail height, never measured from the picture.
                height += Double(images) * InlineImageMetrics.thumbnailHeight
                paragraphs += 1
            } else if !trimmed.isEmpty {
                height += (Double(trimmed.count) / charsPerLine).rounded(.up) * lineHeight
                paragraphs += 1
            }
        }
        return height + Double(max(paragraphs - 1, 0)) * paragraphSpacing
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
