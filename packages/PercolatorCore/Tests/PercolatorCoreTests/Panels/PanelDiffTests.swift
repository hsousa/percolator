import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The line diff behind Compare (#1430).
@Suite(.timeLimit(.minutes(1))) struct PanelDiffTests {
    private func lines(_ range: ClosedRange<Int>) -> [String] { range.map { "l\($0)" } }

    private func text(_ hunk: DiffHunk) -> [String] {
        hunk.lines.map { line in
            let mark = switch line.kind { case .context: " "; case .added: "+"; case .removed: "-" }
            return mark + line.text
        }
    }

    @Test func aChangeShowsThreeLinesAroundItWithBothNumbers() throws {
        var new = lines(1...20)
        new[9] = "changed"
        new.insert("extra", at: 10)
        let hunks = PanelDiff.hunks(from: lines(1...20), to: new)
        let hunk = try #require(hunks.first)
        #expect(hunks.count == 1 && hunk.header == "@@ -7,7 +7,8 @@")
        #expect(text(hunk) == [" l7", " l8", " l9", "-l10", "+changed", "+extra", " l11", " l12", " l13"])
        #expect(hunk.lines.last?.oldNumber == 13 && hunk.lines.last?.newNumber == 14)
        #expect(hunk.lines[3].newNumber == nil && hunk.lines[4].oldNumber == nil)
    }

    @Test func farChangesAreTwoHunksAndNearOnesOne() {
        var far = lines(1...30)
        far[2] = "a"
        far[20] = "b"
        #expect(PanelDiff.hunks(from: lines(1...30), to: far).map(\.header) == ["@@ -1,6 +1,6 @@", "@@ -18,7 +18,7 @@"])
        var near = lines(1...30)
        near[9] = "a"
        near[16] = "b" // six unchanged lines between: their contexts touch
        #expect(PanelDiff.hunks(from: lines(1...30), to: near).count == 1)
        #expect(PanelDiff.hunks(from: lines(1...5), to: lines(1...5)).isEmpty)
    }

    @Test func addedAndDeletedFilesNameTheirEmptySide() throws {
        let changes = PanelDiff.changes(from: ["gone.js": Data("x\n".utf8), "same": Data("s".utf8)], to: ["new.js": Data("a\r\nb\n".utf8), "same": Data("s".utf8)])
        #expect(changes.map(\.path) == ["gone.js", "new.js"] && changes.map(\.status) == [.deleted, .added])
        #expect(changes[0].hunks.map(\.header) == ["@@ -1,1 +0,0 @@"])
        #expect(changes[1].hunks.map(\.header) == ["@@ -0,0 +1,2 @@"])
        #expect(changes[1].hunks.first?.lines.map(\.text) == ["a\r", "b"])
    }

    @Test func binaryAndHugeFilesHaveNoLines() {
        let big = Data(repeating: 0x61, count: PanelDiff.maxBytes + 1)
        let changes = PanelDiff.changes(from: ["a.png": Data([1, 0]), "b": Data()], to: ["a.png": Data([1, 0, 2]), "b": big])
        #expect(changes == [
            PanelFileChange(path: "a.png", status: .modified, isBinary: true), PanelFileChange(path: "b", status: .modified, tooLarge: true),
        ])
    }

    @Test func aRewrittenFilePastTheMatchLimitIsReplacedWhole() throws {
        let half = PanelDiff.maxMatched / 2 + 1
        let old = ["head"] + (0..<half).map { "a\($0)" }
        let new = ["head"] + (0..<half).map { $0 == 1 ? "a1" : "b\($0)" }
        let hunk = try #require(PanelDiff.hunks(from: old, to: new).first)
        #expect(hunk.lines.count { $0.kind == .removed } == half && hunk.lines.count { $0.kind == .added } == half)
        #expect(hunk.lines.first?.text == "head")
    }
}
