import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct MarkdownSegmentsTests {
    @Test func textWithoutTablesIsOneSegment() {
        let text = "# Title\n\nSome *text* with a | pipe.\n\n- one\n- two\n"
        #expect(MarkdownSegments.split(text) == [.markdown(text)])
    }

    @Test func topLevelTablesBecomeTheirOwnSegments() throws {
        let text = """
            ## Context Usage

            | Category | Tokens |
            |:---------|-------:|
            | System prompt | 3.1k |
            | `Bash` tool | **12** |

            Free space: 140k
            """
        let segments = MarkdownSegments.split(text)
        try #require(segments.count == 3)
        #expect(segments[0] == .markdown("## Context Usage"))
        #expect(segments[2] == .markdown("Free space: 140k"))
        guard case .table(let table) = segments[1] else { Issue.record("not a table: \(segments[1])"); return }
        #expect(table.header.map(\.plainText) == ["Category", "Tokens"])
        #expect(table.rows.map { $0.map(\.plainText) } == [["System prompt", "3.1k"], ["Bash tool", "12"]])
        #expect(table.alignments == [.leading, .trailing])
    }

    @Test func cellsKeepTheirInlineStyling() throws {
        let segments = MarkdownSegments.split("| a |\n|---|\n| `code` and **bold** |\n")
        guard case .table(let table) = try #require(segments.first) else { Issue.record("not a table"); return }
        let cell = try #require(table.rows.first?.first)
        let intents = cell.text.runs.compactMap(\.inlinePresentationIntent)
        #expect(intents.contains(.code))
        #expect(intents.contains(.stronglyEmphasized))
    }

    @Test func anEscapedPipeStaysInsideItsCell() throws {
        let segments = MarkdownSegments.split("| a | b |\n|---|---|\n| x \\| y | z |\n")
        guard case .table(let table) = try #require(segments.first) else { Issue.record("not a table"); return }
        #expect(table.rows.first?.map(\.plainText) == ["x | y", "z"])
    }

    @Test func aTableInsideACodeFenceIsLeftToTheMarkdown() {
        let text = "```\n| a | b |\n|---|---|\n| 1 | 2 |\n```\n"
        #expect(MarkdownSegments.split(text) == [.markdown(text)])
    }

    @Test func aTableNestedInAListIsLeftToTheMarkdown() {
        let text = "- item\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n"
        #expect(MarkdownSegments.split(text) == [.markdown(text)])
    }

    @Test func shortRowsArePaddedToTheHeaderWidth() throws {
        let segments = MarkdownSegments.split("| a | b | c |\n|---|---|---|\n| 1 |\n")
        guard case .table(let table) = try #require(segments.first) else { Issue.record("not a table"); return }
        #expect(table.rows.first?.count == 3)
    }

    /// "\r\n" is one Character, so a Character split saw one line while cmark counted many; the second table trapped.
    @Test(arguments: ["\r\n", "\r"])
    func crlfTextWithTwoTablesSplitsLikeLF(newline: String) throws {
        let text = ["Intro", "", "| a | b |", "|---|---|", "| 1 | 2 |", "", "Between", "", "| c |", "|---|", "| 3 |", "", "Outro", ""]
            .joined(separator: newline)
        let segments = MarkdownSegments.split(text)
        try #require(segments.count == 5)
        #expect(segments[0] == .markdown("Intro"))
        #expect(segments[2] == .markdown("Between"))
        #expect(segments[4] == .markdown("Outro"))
        guard case .table(let first) = segments[1], case .table(let second) = segments[3] else {
            Issue.record("expected two tables: \(segments)"); return
        }
        #expect(first.header.map(\.plainText) == ["a", "b"])
        #expect(second.rows.map { $0.map(\.plainText) } == [["3"]])
    }
}
