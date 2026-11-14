import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DiffParserTests {
    static let modified = """
    diff --git a/Sources/A.swift b/Sources/A.swift
    index 1111111..2222222 100644
    --- a/Sources/A.swift
    +++ b/Sources/A.swift
    @@ -1,4 +1,4 @@ func a()
     let a = 1
    -let b = 2
    +let b = 3
     let c = 4
     let d = 5
    @@ -20 +20,2 @@
     tail
    +added
    \\ No newline at end of file

    """

    @Test func parsesHunksWithLineNumbers() throws {
        let parsed = DiffParser.parse(Self.modified)
        #expect(!parsed.isBinary)
        try #require(parsed.hunks.count == 2)
        let first = parsed.hunks[0]
        #expect(first.header == "@@ -1,4 +1,4 @@ func a()")
        #expect((first.oldStart, first.oldCount, first.newStart, first.newCount) == (1, 4, 1, 4))
        #expect(first.lines.map(\.kind) == [.context, .removed, .added, .context, .context])
        #expect(first.lines[0].oldNumber == 1 && first.lines[0].newNumber == 1)
        #expect(first.lines[1].oldNumber == 2 && first.lines[1].newNumber == nil)
        #expect(first.lines[2].oldNumber == nil && first.lines[2].newNumber == 2)
        #expect(first.lines[3].oldNumber == 3 && first.lines[3].newNumber == 3)
        #expect(first.lines[1].text == "let b = 2")
    }

    @Test func aHeaderWithoutCountsMeansOneLine() {
        let second = DiffParser.parse(Self.modified).hunks[1]
        #expect((second.oldStart, second.oldCount, second.newStart, second.newCount) == (20, 1, 20, 2))
        #expect(second.lines.map(\.text) == ["tail", "added"]) // the "No newline" marker is not a line
    }

    @Test func detectsBinaryFiles() {
        let text = "diff --git a/x.png b/x.png\nindex 1..2 100644\nBinary files a/x.png and b/x.png differ\n"
        let parsed = DiffParser.parse(text)
        #expect(parsed.isBinary)
        #expect(parsed.hunks.isEmpty)
    }

    @Test func aRemovedLineThatLooksLikeAFileHeaderIsStillALine() {
        let text = "@@ -1,2 +1,1 @@\n--- not a header\n keep\n"
        let lines = DiffParser.parse(text).hunks[0].lines
        #expect(lines[0].kind == .removed)
        #expect(lines[0].text == "-- not a header")
    }

    @Test func emptyInputHasNoHunks() {
        #expect(DiffParser.parse("").hunks.isEmpty)
    }

    @Test func parsesNumstatIncludingRenamesAndBinaries() {
        let text = "3\t1\tSources/A.swift\0-\t-\timage.png\00\t0\t\0Old.swift\0New.swift\0"
        let entries = DiffParser.parseNumstat(text)
        #expect(entries == [
            DiffParser.NumstatEntry(path: "Sources/A.swift", oldPath: nil, additions: 3, deletions: 1, isBinary: false),
            DiffParser.NumstatEntry(path: "image.png", oldPath: nil, additions: 0, deletions: 0, isBinary: true),
            DiffParser.NumstatEntry(path: "New.swift", oldPath: "Old.swift", additions: 0, deletions: 0, isBinary: false),
        ])
    }

    @Test func parsesNameStatus() {
        let text = "M\0Sources/A.swift\0A\0B.swift\0D\0C.swift\0R100\0Old.swift\0New.swift\0T\0D.swift\0"
        #expect(DiffParser.parseNameStatus(text) == [
            DiffParser.NameStatusEntry(status: .modified, path: "Sources/A.swift", oldPath: nil),
            DiffParser.NameStatusEntry(status: .added, path: "B.swift", oldPath: nil),
            DiffParser.NameStatusEntry(status: .deleted, path: "C.swift", oldPath: nil),
            DiffParser.NameStatusEntry(status: .renamed, path: "New.swift", oldPath: "Old.swift"),
            DiffParser.NameStatusEntry(status: .modified, path: "D.swift", oldPath: nil),
        ])
    }

    @Test func crlfFilesKeepSeparateLinesAndNumbers() {
        let text = "@@ -1,2 +1,3 @@\r\n keep\r\n-old\r\n+foo\r\n+bar\r\n"
        let hunk = DiffParser.parse(text).hunks[0]
        #expect(hunk.header == "@@ -1,2 +1,3 @@\r")
        #expect(hunk.lines.map(\.kind) == [.context, .removed, .added, .added])
        #expect(hunk.lines.map(\.text) == ["keep\r", "old\r", "foo\r", "bar\r"])
        #expect(hunk.lines.map(\.newNumber) == [1, nil, 2, 3])
        #expect(hunk.lines.map(\.oldNumber) == [1, 2, nil, nil])
    }

    @Test func detectsGitBinaryPatch() {
        let text = "diff --git a/x.bin b/x.bin\nindex 1..2 100644\nGIT binary patch\nliteral 3\nabc\n"
        let parsed = DiffParser.parse(text)
        #expect(parsed.isBinary)
        #expect(parsed.hunks.isEmpty)
    }
}
