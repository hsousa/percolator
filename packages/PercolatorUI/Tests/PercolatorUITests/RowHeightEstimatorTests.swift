import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct RowHeightEstimatorTests {
    private func text(_ body: String) -> TranscriptItem { .row(.text(id: "t", text: body, isStreaming: false)) }
    private func estimate(_ item: TranscriptItem, _ width: Double = 700) -> Double {
        RowHeightEstimator.height(for: item, width: width)
    }

    private func tool(_ name: String, input: JSONValue = .object([:]), result: String? = nil) -> TranscriptItem {
        .row(.tool(ToolRow(id: "k", name: name, input: input,
                           result: result.map { ToolResult(toolUseID: "k", content: $0, isError: false, truncated: false) },
                           children: [])))
    }

    @Test func everyKindIsPositive() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)
        let items: [TranscriptItem] = [
            .loadEarlier, .bottom, text(""), text("hello"),
            .row(.prompt(UserMessage(id: "p", text: "hi", parentToolUseID: nil))),
            .row(.thinking(id: "th", text: "hmm", isStreaming: false)),
            tool("Bash", result: "ok"), tool("Task"),
            .row(.turn(id: "u", result, limit: nil)),
            .row(.exit(id: "e", ProcessExit(status: 1, signaled: false, message: "boom\nline"))),
            .row(.exit(id: "e2", ProcessExit(status: 0, signaled: false, message: nil))),
            .row(.agentExit(AgentExit(reason: .crashed, message: nil, at: .now))),
            .row(.notice(id: "n", .object(["a": .number(1)]))),
            .row(.agentNotice(id: "an", AgentNotice(level: .info, text: ""))),
            .row(.agentNotice(id: "an2", AgentNotice(level: .error, text: "boom")))
        ]
        for item in items {
            #expect(estimate(item) > 0)
            #expect(estimate(item, 0) > 0)
            #expect(estimate(item, -50) > 0)
        }
    }

    @Test func anAgentNoticeGrowsWithItsText() {
        func notice(_ text: String) -> TranscriptItem { .row(.agentNotice(id: "n", AgentNotice(level: .warning, text: text))) }
        let short = estimate(notice("Short"))
        #expect(short > 0)
        #expect(estimate(notice(String(repeating: "word ", count: 200))) > short)
        #expect(estimate(notice("one\ntwo\nthree")) > short)
    }

    /// #477: an inline file image adds its fixed thumbnail height (never measured from the picture); a web image doesn't.
    @Test func inlineFileImagesAddTheThumbnailHeight() {
        let plain = estimate(text("Here it is:"))
        let one = estimate(text("Here it is:\n\n![shot](shots/a.png)"))
        let two = estimate(text("Here it is:\n\n![a](a.png) ![b](/tmp/b.png)"))
        let web = estimate(text("Here it is:\n\n![a](https://example.com/a.png)"))
        #expect(one - plain >= InlineImageMetrics.thumbnailHeight)
        #expect(two - one == InlineImageMetrics.thumbnailHeight)
        #expect(web - plain < InlineImageMetrics.thumbnailHeight)
        #expect(estimate(text("![a](a.png)"), 400) == estimate(text("![a](a.png)"), 700), "the thumbnail's height doesn't wrap")
    }

    @Test func narrowerWidthIsTallerForText() {
        let body = String(repeating: "word ", count: 200)
        #expect(estimate(text(body), 300) > estimate(text(body), 900))
    }

    @Test func monotonicInTextLength() {
        var previous = 0.0
        for count in [1, 20, 100, 400, 1600] {
            let height = estimate(text(String(repeating: "a", count: count)))
            #expect(height >= previous)
            previous = height
        }
    }

    @Test func largeTableIsTallerThanSmall() {
        func table(_ rows: Int) -> String {
            (["| a | b |", "|---|---|"] + (0..<rows).map { "| \($0) | x |" }).joined(separator: "\n")
        }
        #expect(estimate(text(table(40))) > estimate(text(table(5))))
    }

    @Test func fencedCodeCountsItsLines() {
        func code(_ lines: Int) -> String {
            "```\n" + (0..<lines).map { "line \($0)" }.joined(separator: "\n") + "\n```"
        }
        #expect(estimate(text(code(30))) > estimate(text(code(3))))
    }

    /// `HighlightedCodeBlock` scrolls long lines sideways (#558): each source line is one line at its metrics, under the
    /// language + copy header (#92).
    @Test func fencedCodeLinesNeverWrap() {
        let chrome = CodeBlockMetrics.chrome
        let wide = "```\n" + String(repeating: "wide ", count: 200) + "\n```"
        #expect(RowHeightEstimator.markdown(wide, width: 300) == CodeBlockMetrics.lineHeight + chrome)
        #expect(RowHeightEstimator.markdown("```py\na\nb\n```", width: 300) == 2 * CodeBlockMetrics.lineHeight + chrome)
    }

    @Test func paragraphsAddUp() {
        #expect(estimate(text("one\n\ntwo\n\nthree")) > estimate(text("one")))
    }

    @Test func collapsedToolAndTurnAreConstant() {
        #expect(estimate(tool("Bash", result: "a")) == estimate(tool("Bash", result: String(repeating: "a\n", count: 500))))
        #expect(estimate(tool("Bash"), 300) == estimate(tool("Bash"), 1200))
    }

    @Test func aScreenshotRowWithAPictureIsEstimatedWithItsPicture() {
        let picture = ToolResultImage(mimeType: "image/jpeg", data: Data([1]), width: 640, height: 400)
        func screenshot(_ images: [ToolResultImage]?) -> TranscriptItem {
            let result = ToolResult(toolUseID: "k", content: "Screenshot of mac:b1.\n[image]", isError: false, truncated: false, images: images)
            return .row(.tool(ToolRow(id: "k", name: "mcp__percolator__browser_screenshot", input: .object([:]), result: result, children: [])))
        }
        let with = estimate(screenshot([picture]))
        let without = estimate(screenshot(nil))
        #expect(without == RowHeightEstimator.toolLineHeight)
        #expect(with >= RowHeightEstimator.toolLineHeight + ToolBodyMetrics.maxContentHeight)
        #expect(estimate(screenshot([picture, picture])) == with + ToolBodyMetrics.maxContentHeight)
    }

    @Test func expandedByDefaultToolIsTallerThanCollapsed() {
        let edit: JSONValue = .object([
            "file_path": .string("/a.swift"),
            "old_string": .string("a\nb"),
            "new_string": .string("a\nb\nc\nd")
        ])
        let item = tool("Edit", input: edit)
        guard case .row(.tool(let row)) = item else { Issue.record("not a tool row"); return }
        #expect(ToolSummary(row).expandsByDefault)
        #expect(estimate(item) > estimate(tool("Bash")))
    }

    @Test func tinyWidthDoesNotBlowUp() {
        let height = estimate(text(String(repeating: "a", count: 10_000)), 1)
        #expect(height.isFinite)
        #expect(height > 0)
    }

    @Test func nonFiniteWidthFallsBackToADefault() {
        let body = text(String(repeating: "word ", count: 100))
        for width in [Double.nan, .infinity, -.infinity] {
            let height = estimate(body, width)
            #expect(height.isFinite)
            #expect(height > 0)
        }
        #expect(estimate(body, .nan) == estimate(body, RowHeightEstimator.defaultWidth))
    }

    /// The renderer puts a block gap between blocks only, list item spacing between items, nothing between a paragraph's
    /// lines (#552); a heading gets the larger gap above it and the smaller below (#660).
    @Test func markdownGapsAreBetweenBlocksNotLines() {
        let line = RowHeightEstimator.markdownLineHeight
        let para = RowHeightEstimator.gap(.paragraph), item = RowHeightEstimator.gap(.item)
        let above = RowHeightEstimator.gap(.beforeHeading), below = RowHeightEstimator.gap(.afterHeading)
        #expect(RowHeightEstimator.markdown("- a\n- b\n- c", width: 700) == 3 * line + 2 * item)
        // A paragraph's source lines join (soft breaks); a hard break, list item or heading starts a line.
        #expect(RowHeightEstimator.markdown("one\ntwo", width: 700) == line)
        #expect(RowHeightEstimator.markdown("> quoted\n> more", width: 700) == line)
        #expect(RowHeightEstimator.markdown("one  \ntwo", width: 700) == 2 * line)
        #expect(RowHeightEstimator.markdown("one\\\ntwo", width: 700) == 2 * line)
        #expect(RowHeightEstimator.markdown("- a\n* b\n+ c\n1. d\n2) e", width: 700) == 5 * line + 4 * item)
        // Without blank lines the renderer still separates a heading and a list from the prose around them.
        #expect(RowHeightEstimator.markdown("intro\n- a\n- b\n# h\ntext", width: 700) == 5 * line + para + item + above + below)
        #expect(RowHeightEstimator.markdown("> - a\n> - b", width: 700) == 2 * line + item)
        // Joined lines wrap together: three 40-character lines are two wrapped lines at 85 characters per line.
        let forty = String(repeating: "a", count: 40)
        #expect(RowHeightEstimator.markdown([forty, forty, forty].joined(separator: "\n"), width: 700) == 2 * line)
        #expect(RowHeightEstimator.markdown("a\n\nb", width: 700) == 2 * line + para)
        #expect(RowHeightEstimator.markdown("## H\n\npara\n\n- one\n- two\n", width: 700) == 4 * line + below + para + item)
        #expect(RowHeightEstimator.markdown("a\n\n\n\nb", width: 700) == 2 * line + para)
        // A loose list is still one run; an item's later paragraph and text after the list get their gap.
        #expect(RowHeightEstimator.markdown("- a\n\n- b\n\n  more\n\n- c\n\nafter", width: 700) == 5 * line + 2 * para + 2 * item)
        // After a code block the blocks' own spacing, whatever follows; a heading's gaps hold across blank lines.
        let code = CodeBlockMetrics.chrome + CodeBlockMetrics.lineHeight
        #expect(RowHeightEstimator.markdown("```\nx\n```\n# H", width: 700) == code + RowHeightEstimator.blockSpacing + line)
        #expect(RowHeightEstimator.markdown("a\n\n# H\n\nb", width: 700) == 3 * line + above + below)
    }

    /// A thematic break is a 1 pt divider between blocks, not a prose line (#660 review); under a paragraph line `---`
    /// makes that line a heading instead.
    @Test func aThematicBreakIsADividerNotALine() {
        let line = RowHeightEstimator.markdownLineHeight
        for rule in ["---", "***", "___", "- - -"] {
            #expect(RowHeightEstimator.markdown("a\n\n\(rule)\n\nb", width: 700) == 2 * line + 1 + RowHeightEstimator.blockSpacing, "\(rule)")
        }
        #expect(RowHeightEstimator.isThematicBreak("--") == false)
        #expect(RowHeightEstimator.isThematicBreak("-*-") == false)
        #expect(RowHeightEstimator.markdown("Title\n---", width: 700) == line, "a setext heading: one line")
    }

    /// The gaps are ordered as the design has them: most above a heading, then between paragraphs, least below one.
    @Test func headingGapsBracketTheParagraphGap() {
        #expect(RowHeightEstimator.gap(.beforeHeading) > RowHeightEstimator.gap(.paragraph))
        #expect(RowHeightEstimator.gap(.paragraph) > RowHeightEstimator.gap(.afterHeading))
    }

    /// Prose wraps at its readable width (#660): any wider row estimates as the cap does.
    @Test func proseWrapsAtTheProseWidthCap() {
        let body = String(repeating: "word ", count: 400)
        let cap = Double(ContentWidth.prose)
        #expect(RowHeightEstimator.markdown(body, width: cap + 32) == RowHeightEstimator.markdown(body, width: cap))
        #expect(RowHeightEstimator.markdown(body, width: cap - 100) > RowHeightEstimator.markdown(body, width: cap))
    }

    /// Tool lines and thoughts sit on the compact insets, messages on the standard ones (#660).
    @Test func oneLinersUseTheCompactInsets() {
        let compact = TranscriptRowInsets.compact, standard = TranscriptRowInsets.standard
        #expect(compact < standard)
        #expect(RowHeightEstimator.toolLineHeight == 2 * compact + 18)
        #expect(RowHeightEstimator.thinkingLineHeight == 2 * compact + 15)
        #expect(TranscriptRowInsets.vertical(for: tool("Bash")) == compact)
        #expect(TranscriptRowInsets.vertical(for: tool("Task")) == compact)
        #expect(TranscriptRowInsets.vertical(for: .row(.thinking(id: "th", text: "hmm", isStreaming: false))) == compact)
        #expect(TranscriptRowInsets.vertical(for: text("hi")) == standard)
        #expect(TranscriptRowInsets.vertical(for: prompt("hi")) == standard)
        #expect(TranscriptRowInsets.vertical(for: .loadEarlier) == standard)
        #expect(RowHeightEstimator.rowInsets == 2 * standard)
    }

    @Test func topLevelMessagesIncludeTheActionStrip() {
        #expect(estimate(prompt("hi")) == promptChrome + RowHeightEstimator.proseLineHeight)
        #expect(estimate(text("hello")) == RowHeightEstimator.rowInsets
            + RowHeightEstimator.markdown("hello", width: 700 - RowHeightEstimator.horizontalPadding) + MessageActions.stripHeight)
        let thinking = TranscriptItem.row(.thinking(id: "th", text: "hmm", isStreaming: false))
        #expect(estimate(thinking) == RowHeightEstimator.thinkingLineHeight)
    }

    // MARK: Prompt bubbles

    private func prompt(_ body: String) -> TranscriptItem {
        .row(.prompt(UserMessage(id: "p", text: body, parentToolUseID: nil)))
    }

    /// The bubble's text width in a row `width` wide.
    private func bubbleTextWidth(_ width: Double = 700) -> Double {
        (width - RowHeightEstimator.horizontalPadding) * PromptBubbleMetrics.widthFraction
            - 2 * PromptBubbleMetrics.horizontalPadding
    }

    /// Everything a prompt row adds around its text: row insets, the bubble's vertical padding and the action strip.
    private var promptChrome: Double {
        RowHeightEstimator.rowInsets + 2 * PromptBubbleMetrics.verticalPadding + MessageActions.stripHeight
    }

    private var line: Double { RowHeightEstimator.proseLineHeight }
    private var spacing: Double { RowHeightEstimator.proseLineSpacing }
    /// `count` lines of a prompt's prose, line spacing between them.
    private func height(_ count: Int) -> Double { Double(count) * line + Double(count - 1) * spacing }
    private var charsPerLine: Int { Int(bubbleTextWidth() / RowHeightEstimator.proseCharWidth) }
    /// The most lines that fit under the clamp.
    private var fit: Int { Int((PromptBubbleMetrics.clampHeight + spacing) / (line + spacing)) }
    private func lines(_ count: Int) -> String { (0..<count).map { "line \($0)" }.joined(separator: "\n") }

    @Test func aShortPromptWrapsAtTheBubbleWidthWithNoToggle() {
        // One line across the full content width, two inside the 85% bubble.
        let bubblePadding = 2 * PromptBubbleMetrics.horizontalPadding
        let fullChars = Int((700 - RowHeightEstimator.horizontalPadding - bubblePadding) / RowHeightEstimator.proseCharWidth)
        let body = String(repeating: "a", count: (fullChars + charsPerLine) / 2)
        #expect(body.count > charsPerLine && body.count <= fullChars)
        #expect(estimate(prompt(body)) == promptChrome + height(2))
    }

    @Test func promptsArePlainTextWithNoParagraphGapsOrMarkdown() {
        // Blank lines count as lines; fences and table rows are just lines of text.
        #expect(estimate(prompt("one\n\ntwo")) == promptChrome + height(3))
        #expect(estimate(prompt("```\ncode\n```")) == promptChrome + height(3))
        #expect(estimate(prompt("| a | b |\n|---|---|")) == promptChrome + height(2))
    }

    @Test func aVeryLongPromptEstimatesTheClampPlusTheToggle() {
        let clamped = promptChrome + PromptBubbleMetrics.clampHeight + PromptBubbleMetrics.toggleHeight
        #expect(estimate(prompt(lines(200))) == clamped)
        #expect(estimate(prompt(lines(2000))) == clamped)
        #expect(estimate(prompt(lines(200)), 300) == clamped)
    }

    @Test func aPromptAtOrJustUnderTheClampHasNoToggle() {
        // `fit` lines are just under the clamp.
        #expect(height(fit) <= PromptBubbleMetrics.clampHeight && height(fit + 1) > PromptBubbleMetrics.clampHeight)
        #expect(estimate(prompt(lines(fit))) == promptChrome + height(fit))
        // One more overflows.
        #expect(estimate(prompt(lines(fit + 1))) == promptChrome + PromptBubbleMetrics.clampHeight + PromptBubbleMetrics.toggleHeight)
        // A single paragraph wrapping to `fit` lines fits; one more line of it overflows.
        let wrapped = String(repeating: "a", count: charsPerLine * fit)
        #expect(estimate(prompt(wrapped)) == promptChrome + height(fit))
        #expect(estimate(prompt(wrapped + "a")) == promptChrome + PromptBubbleMetrics.clampHeight + PromptBubbleMetrics.toggleHeight)
    }

    /// Prompts count plain lines, not Markdown ones (that overflowed at 8 lines); the view's text clamps past `fit`.
    @Test func aTenLinePromptIsNotClamped() {
        #expect(fit >= 10)
        #expect(estimate(prompt(lines(10))) == promptChrome + height(10))
    }

    @Test func aPromptWithANonFiniteWidthStillEstimatesFinitely() {
        let short = prompt("hello there")
        let long = prompt(String(repeating: "word ", count: 2000))
        for item in [short, long] {
            for width in [Double.nan, .infinity, -.infinity, 0, -50] {
                let height = estimate(item, width)
                #expect(height.isFinite)
                #expect(height > 0)
            }
            #expect(estimate(item, .nan) == estimate(item, RowHeightEstimator.defaultWidth))
        }
    }

    @Test func aQueuedRowIsAPromptBubblePlusItsCaption() {
        for body in [String(repeating: "queued words ", count: 30), lines(200)] {
            let queued = TranscriptItem.row(.queued(QueuedPrompt(id: "q", text: body, queuedAt: .now), paused: false))
            #expect(estimate(queued) == estimate(prompt(body)) + RowHeightEstimator.queuedCaptionHeight)
            #expect(estimate(queued, 0) > 0)
        }
    }

    private static let image = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
    private static let entry = PromptAttachment(number: 2, id: image.id, info: image)

    @Test func aPromptWithAttachmentsAddsTheRowAndItsSpacing() {
        let plain = estimate(prompt("hi"))
        let with = estimate(.row(.prompt(UserMessage(id: "p", text: "hi", parentToolUseID: nil, attachments: [Self.entry]))))
        #expect(with == plain + PromptBubbleMetrics.attachmentRowHeight + PromptBubbleMetrics.attachmentRowSpacing)
    }

    @Test func aClampedPromptWithAttachmentsAddsTheSameRow() {
        let long = lines(200)
        let plain = estimate(prompt(long))
        let with = estimate(.row(.prompt(UserMessage(id: "p", text: long, parentToolUseID: nil, attachments: [Self.entry]))))
        #expect(with == plain + PromptBubbleMetrics.attachmentRowHeight + PromptBubbleMetrics.attachmentRowSpacing)
    }

    @Test func anAttachmentOnlyPromptHasNoBubble() {
        let height = estimate(.row(.prompt(UserMessage(id: "p", text: "", parentToolUseID: nil, attachments: [Self.entry]))))
        #expect(height == RowHeightEstimator.rowInsets + PromptBubbleMetrics.attachmentRowHeight + MessageActions.stripHeight)
    }

    /// Chips show `Image #n` for `[Image #n]` (same line height, never longer), so the estimate over the raw text stays right.
    @Test func aPromptWithATokenEstimatesLikePlainTextOfTheSameLength() {
        let token = "see [Image #2] now"
        let plain = estimate(prompt(String(repeating: "x", count: token.count)))
        let with = estimate(.row(.prompt(UserMessage(id: "p", text: token, parentToolUseID: nil, attachments: [Self.entry]))))
        #expect(with == plain + PromptBubbleMetrics.attachmentRowHeight + PromptBubbleMetrics.attachmentRowSpacing)
    }

    @Test func attachmentsWithoutInfoDrawNoRow() {
        let bare = UserMessage(id: "p", text: "hi", parentToolUseID: nil, attachments: [PromptAttachment(number: 1, id: Self.image.id)])
        #expect(estimate(.row(.prompt(bare))) == estimate(prompt("hi")))
    }

    @Test func aQueuedPromptWithAttachmentsCountsThemToo() {
        let info = Self.image
        let queued = QueuedPrompt(id: "q", text: "hi", queuedAt: .now, attachments: [PromptAttachment(number: 1, id: info.id, info: info)])
        let bare = QueuedPrompt(id: "q", text: "hi", queuedAt: .now)
        let delta = estimate(.row(.queued(queued, paused: false))) - estimate(.row(.queued(bare, paused: false)))
        #expect(delta == PromptBubbleMetrics.attachmentRowHeight + PromptBubbleMetrics.attachmentRowSpacing)
    }

    // MARK: Conversation column cap

    private var columnItems: [TranscriptItem] {
        let body = String(repeating: "word ", count: 400)
        return [
            text(body),
            text("```\n" + String(repeating: "x", count: 300) + "\n```"),
            .row(.prompt(UserMessage(id: "p", text: body, parentToolUseID: nil))),
            .row(.queued(QueuedPrompt(id: "q", text: body, queuedAt: .distantPast), paused: false)),
            .row(.exit(id: "e", ProcessExit(status: 1, signaled: false, message: String(repeating: "boom ", count: 100))))
        ]
    }

    @Test func widthsPastTheColumnEstimateAsTheColumn() {
        let cap = Double(ContentWidth.conversation)
        for item in columnItems {
            let atCap = estimate(item, cap)
            #expect(estimate(item, 1200) == atCap)
            #expect(estimate(item, 3000) == atCap)
            #expect(estimate(item, cap + 0.5) == atCap)
        }
    }

    @Test func widthsBelowTheColumnStillChangeTheEstimate() {
        let cap = Double(ContentWidth.conversation)
        let body = text(String(repeating: "word ", count: 400))
        #expect(estimate(body, cap - 200) > estimate(body, cap))
        #expect(estimate(body, 400) > estimate(body, cap - 200))
    }

    @Test func nonFiniteWidthUsesTheDefaultWidth() {
        for item in columnItems {
            let fallback = estimate(item, RowHeightEstimator.defaultWidth)
            #expect(estimate(item, .infinity) == fallback)
            #expect(estimate(item, -.infinity) == fallback)
            #expect(estimate(item, .nan) == fallback)
        }
        #expect(RowHeightEstimator.defaultWidth <= Double(ContentWidth.conversation))
    }

    @Test func widthsBelowTheMinimumEstimateAsTheMinimum() {
        let floor = RowHeightEstimator.minimumWidth + RowHeightEstimator.horizontalPadding
        for item in columnItems {
            let atFloor = estimate(item, floor)
            #expect(estimate(item, floor - 1) == atFloor)
            #expect(estimate(item, 50) == atFloor)
            #expect(estimate(item, 0) == atFloor)
            #expect(estimate(item, -50) == atFloor)
        }
    }
}
