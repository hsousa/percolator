import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct DiffPresentationTests {
    @Test func everyStatusHasASymbolAndALabel() {
        let statuses: [DiffFileStatus] = [.added, .modified, .deleted, .renamed, .untracked]
        for status in statuses {
            #expect(!DiffPresentation.symbol(for: status).isEmpty)
        }
        #expect(DiffPresentation.symbol(for: .added) != DiffPresentation.symbol(for: .deleted))
    }

    @Test func countsReadPlusAndMinus() {
        let file = DiffFileSummary(path: "a", status: .modified, additions: 12, deletions: 3, hash: "h")
        #expect(DiffPresentation.counts(file) == "+12 −3")
        let binary = DiffFileSummary(path: "b", status: .modified, additions: 0, deletions: 0, isBinary: true, hash: "h")
        #expect(DiffPresentation.counts(binary) == "binary")
        let big = DiffFileSummary(path: "c", status: .modified, additions: 9000, deletions: 1, tooLarge: true, hash: "h")
        #expect(DiffPresentation.counts(big) == "+9000 −1")
    }

    @Test func emptyLinesDrawAsASpaceHighlightedOrNot() {
        #expect(String(DiffFileView.lineText(nil, plain: "").characters) == " ")
        #expect(String(DiffFileView.lineText(AttributedString(""), plain: "").characters) == " ")
        #expect(String(DiffFileView.lineText(AttributedString("let a"), plain: "let a").characters) == "let a")
        #expect(String(DiffFileView.lineText(nil, plain: "x").characters) == "x")
    }

    @Test func languageComesFromTheExtension() {
        #expect(DiffPresentation.language(forPath: "Sources/A.swift") == "swift")
        #expect(DiffPresentation.language(forPath: "a/b/page.TSX") == "tsx")
        #expect(DiffPresentation.language(forPath: "Makefile") == nil)
    }

    @Test func columnsCountTabStopsAndWideCharacters() {
        #expect(DiffPresentation.columns("") == 0)
        #expect(DiffPresentation.columns("abc") == 3)
        #expect(DiffPresentation.columns("\tx") == 5)
        #expect(DiffPresentation.columns("ab\tx") == 5)
        #expect(DiffPresentation.columns("日本") == 4)
        #expect(DiffPresentation.columns("ok 👍") == 5)
    }

    @Test func emphasisMarksTheMiddleBetweenTheCommonPrefixAndSuffix() {
        let result = DiffPresentation.emphasis(old: "let value = 12;", new: "let value = 345;")
        #expect(result.old == 12 ..< 14)
        #expect(result.new == 12 ..< 15)
        #expect(DiffPresentation.emphasis(old: "same", new: "same").old == nil)
        #expect(DiffPresentation.emphasis(old: "", new: "added").new == 0 ..< 5)
    }

    @Test func rowsInterleaveHunkHeadersAndLinesAndPairEmphasis() throws {
        let file = DiffFile(
            sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), path: "A.swift", hash: "h", isBinary: false, tooLarge: false,
            hunks: [DiffHunk(
                header: "@@ -1,2 +1,2 @@", oldStart: 1, oldCount: 2, newStart: 1, newCount: 2,
                lines: [
                    DiffHunkLine(kind: .context, oldNumber: 1, newNumber: 1, text: "keep"),
                    DiffHunkLine(kind: .removed, oldNumber: 2, newNumber: nil, text: "let b = 2"),
                    DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 2, text: "let b = 3"),
                ]
            )]
        )
        let rows = DiffPresentation.rows(for: file)
        try #require(rows.count == 4)
        #expect(rows[0].kind == .hunkHeader("@@ -1,2 +1,2 @@"))
        guard case let .line(removed, removedEmphasis) = rows[2].kind, case let .line(added, addedEmphasis) = rows[3].kind else {
            Issue.record("expected two lines"); return
        }
        #expect(removed.kind == .removed && added.kind == .added)
        #expect(removedEmphasis == 8 ..< 9)
        #expect(addedEmphasis == 8 ..< 9)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }
}

@Suite(.timeLimit(.minutes(1))) struct FocusRestoreOnceTests {
    @Test func aRestoreIsPendingUntilSpentAndNeverWithoutWanting() {
        var restore = FocusRestoreOnce()
        #expect(restore.isPending(wanted: true))
        #expect(!restore.isPending(wanted: false))
        restore.spend()
        #expect(!restore.isPending(wanted: true))
    }
}
