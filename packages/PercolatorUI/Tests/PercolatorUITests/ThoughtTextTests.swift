import Foundation
import Testing
@testable import PercolatorUI

/// #1291: Codex's reasoning summaries are bold one-line headlines; a thought of only those reads as one line.
@Suite(.timeLimit(.minutes(1))) struct ThoughtTextTests {
    @Test func aThoughtOfOnlyHeadlinesIsItsHeadlines() {
        #expect(ThoughtText.headlines("**Refining head silhouette**") == ["Refining head silhouette"])
        #expect(ThoughtText.headlines("**Refining head silhouette**\n\n**Scaling upper portrait**")
            == ["Refining head silhouette", "Scaling upper portrait"])
        // Whitespace around paragraphs and extra blank lines don't matter.
        #expect(ThoughtText.headlines("  **A** \n\n\n\n**B**\n") == ["A", "B"])
        // A headline repeated back to back reads once.
        #expect(ThoughtText.headlines("**Writing source**\n\n**Writing source**") == ["Writing source"])
        #expect(ThoughtText.line(["A", "B"]) == "A · B")
    }

    /// A headline still streaming (no closing `**` yet) already counts, so the row never flips to an expandable thought.
    @Test func aHeadlineStillStreamingCounts() {
        #expect(ThoughtText.headlines("**Refining hea") == ["Refining hea"])
        #expect(ThoughtText.headlines("**A**\n\n**B") == ["A", "B"])
        #expect(ThoughtText.headlines("**") == nil)
        #expect(ThoughtText.headlines("**A**\n\n**") == ["A"])
    }

    @Test func proseIsNoHeadline() {
        #expect(ThoughtText.headlines("") == nil)
        #expect(ThoughtText.headlines(" \n ") == nil)
        #expect(ThoughtText.headlines("I should read the file first.") == nil)
        // A heading over prose (Codex's detailed summaries) is prose.
        #expect(ThoughtText.headlines("**Planning**\n\nI will read the file first.") == nil)
        // Bold inside a sentence is no headline, nor is bold over two lines.
        #expect(ThoughtText.headlines("**Note:** this matters") == nil)
        #expect(ThoughtText.headlines("I must **not** do that") == nil)
        #expect(ThoughtText.headlines("**one\ntwo**") == nil)
    }

    @Test func theLastHeadlineIsWhatTheAgentDoesNow() {
        #expect(ThoughtText.lastHeadline("**A**\n\n**B**") == "B")
        #expect(ThoughtText.lastHeadline("**Planning**\n\nI will read the file first.") == "Planning")
        #expect(ThoughtText.lastHeadline("**A**\n\n**Still stream") == "Still stream")
        #expect(ThoughtText.lastHeadline("Just prose, **with** bold.") == nil)
        #expect(ThoughtText.lastHeadline("") == nil)
    }

    /// Claude's summaries (one short paragraph) and headlines are brief: shown as their words. Full thinking isn't.
    @Test func briefThoughtsAreHeadlinesOrOneShortParagraph() {
        #expect(ThoughtText.isBrief("**A**\n\n**B**"))
        #expect(ThoughtText.isBrief("I've traced the adapter; next I'm checking the session.\n\n"))
        #expect(!ThoughtText.isBrief(""))
        #expect(!ThoughtText.isBrief("First this.\n\nThen that."))
        #expect(!ThoughtText.isBrief(String(repeating: "x", count: ThoughtText.briefLimit + 1)))
        #expect(ThoughtText.isBrief(String(repeating: "x", count: ThoughtText.briefLimit)))
    }

    /// A thought on one line: its last headline, a brief thought's words, long prose's last headline or nothing.
    @Test func aThoughtsSummaryIsOneLine() {
        #expect(ThoughtText.summary("**A**\n\n**B**") == "B")
        #expect(ThoughtText.summary("Checking the **live**\nsession.") == "Checking the live session.")
        #expect(ThoughtText.summary("**Planning**\n\nI will read the file first.") == "Planning")
        #expect(ThoughtText.summary("First this.\n\nThen that.") == nil)
        #expect(ThoughtText.summary("") == nil)
        // Markers inside a headline are dropped too.
        #expect(ThoughtText.summary("**Updating `ToolLayout.group`**") == "Updating ToolLayout.group")
        #expect(ThoughtText.showsWords("**A**", isStreaming: true) && !ThoughtText.showsWords("So far.", isStreaming: true))
        #expect(ThoughtText.showsWords("So far.", isStreaming: false))
    }

    /// Prose thoughts draw their inline Markdown: no `**` markers left, the strong run bold.
    @Test func proseKeepsItsWordsWithoutTheMarkers() {
        let styled = ThoughtText.styled("**Planning**\n\nRead `a.swift`, *then* edit.")
        #expect(String(styled.characters) == "Planning\n\nRead a.swift, then edit.")
        let strong = styled.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(strong.map { String(styled[$0.range].characters) } == "Planning")
        #expect(styled.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        #expect(styled.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        // An unclosed marker (still streaming) stays as typed.
        #expect(String(ThoughtText.styled("so **far").characters) == "so **far")
    }

    /// A link in a thought is its words only: nothing a click could open past `LinkOpener`.
    @Test func linksAreTheirWordsOnly() {
        let styled = ThoughtText.styled("see [the docs](https://example.com) and **this**")
        #expect(String(styled.characters) == "see the docs and this")
        #expect(styled.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }

    /// Text with no Markdown marker, or past the parse cap, is kept as typed without a parse.
    @Test func plainAndHugeThoughtsAreNotParsed() {
        #expect(String(ThoughtText.styled("just words, no markers").characters) == "just words, no markers")
        let huge = "**a** " + String(repeating: "x", count: ThoughtText.parseLimit)
        #expect(String(ThoughtText.styled(huge).characters) == huge)
    }
}
