import Foundation
import Testing
@testable import PercolatorUI

/// The palette's `:line[:column]` query (#1171): what it asks for, and where that lands in the text (clamped).
@Suite(.timeLimit(.minutes(1))) struct EditorGoToLineTests {
    @Test(arguments: [
        (":120", EditorGoToLine.Request(line: 120, column: nil)),
        (":120:4", EditorGoToLine.Request(line: 120, column: 4)),
        (" :7 ", EditorGoToLine.Request(line: 7, column: nil)),
        (":0", EditorGoToLine.Request(line: 0, column: nil)),
        (":99999999999999999999999", EditorGoToLine.Request(line: .max, column: nil)),
    ])
    func aColonAndDigitsAskForALine(query: String, request: EditorGoToLine.Request) {
        #expect(EditorGoToLine.parse(query) == request)
    }

    @Test(arguments: ["", ":", "120", ":abc", ":12a", "::", ":12:", ":12:4:1", ":-3", ": 12", ":12 :4", ":١٢"])
    func anythingElseIsNoLine(query: String) {
        #expect(EditorGoToLine.parse(query) == nil)
    }

    private func target(_ request: EditorGoToLine.Request, _ text: String) -> EditorGoToLine.Target {
        EditorGoToLine.target(request, lines: EditorLineIndex(text), text: text as NSString)
    }

    @Test func aLineAndColumnLandOnTheirOffset() {
        let lines = "one\ntwo\r\nthree"
        #expect(target(.init(line: 2, column: 2), lines) == .init(line: 2, column: 2, location: 5))
        #expect(target(.init(line: 3, column: nil), lines) == .init(line: 3, column: 1, location: 9))
        #expect(target(.init(line: 1, column: 1), lines) == .init(line: 1, column: 1, location: 0))
    }

    @Test func outOfRangeClampsToTheText() {
        let lines = "one\ntwo\r\nthree"
        // Past the last line: the last line; line 0: the first.
        #expect(target(.init(line: 99, column: nil), lines) == .init(line: 3, column: 1, location: 9))
        #expect(target(.init(line: 0, column: 3), lines) == .init(line: 1, column: 3, location: 2))
        #expect(target(.init(line: .max, column: .max), lines) == .init(line: 3, column: 6, location: 14))
        // A column past the line's end: its end, before the break (never inside a CRLF).
        #expect(target(.init(line: 2, column: 40), lines) == .init(line: 2, column: 4, location: 7))
        #expect(target(.init(line: 2, column: 0), lines) == .init(line: 2, column: 1, location: 4))
    }

    @Test func anEmptyTextHasOneLine() {
        #expect(target(.init(line: 5, column: 5), "") == .init(line: 1, column: 1, location: 0))
    }

    /// A column counts UTF-16 units like the strip's `Col`, but never lands inside a surrogate pair.
    @Test func aColumnNeverSplitsASurrogatePair() {
        let lines = "a😀b"
        #expect(target(.init(line: 1, column: 3), lines) == .init(line: 1, column: 2, location: 1))
        #expect(target(.init(line: 1, column: 4), lines) == .init(line: 1, column: 4, location: 3))
    }
}
