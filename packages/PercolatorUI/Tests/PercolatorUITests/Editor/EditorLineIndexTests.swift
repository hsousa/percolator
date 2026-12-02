import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct EditorLineIndexTests {
    @Test func countsLinesAndBreaksOfEveryKind() {
        let index = EditorLineIndex("a\nb\r\nc\rd")
        #expect(index.starts == [2, 5, 7])
        #expect(index.breaks == [.lf, .crlf, .cr])
        #expect(index.lineCount == 4)
        #expect(EditorLineIndex("").lineCount == 1)
        #expect(EditorLineIndex("x\n").lineCount == 2)
    }

    @Test func positionsAreOneBasedLineAndColumn() {
        let index = EditorLineIndex("ab\ncd\r\nef")
        #expect(index.position(of: 0) == (1, 1))
        #expect(index.position(of: 2) == (1, 3))
        #expect(index.position(of: 3) == (2, 1))
        #expect(index.position(of: 7) == (3, 1))
        #expect(index.position(of: 99) == (3, 3))
        #expect(index.end(ofLine: 1) == 5)
        #expect(index.end(ofLine: 2) == 9)
    }

    /// Every op leaves the index equal to one built from scratch, including breaks joined or split at an edge.
    @Test(arguments: [
        ("a\rb", TextOp(offset: 2, length: 0, text: "\n")),  // \r + \n join
        ("a\r\nb", TextOp(offset: 2, length: 0, text: "x")),  // \r\n split
        ("a\r\nb", TextOp(offset: 1, length: 1, text: "")),  // \r of a \r\n removed
        ("a\r\nb", TextOp(offset: 2, length: 1, text: "")),  // \n of a \r\n removed
        ("ab\ncd", TextOp(offset: 1, length: 3, text: "Z\r")),  // across lines, ends on a \r before `d`
        ("x\ny\n", TextOp(offset: 0, length: 4, text: "")),  // everything
        ("", TextOp(offset: 0, length: 0, text: "one\r\ntwo\nthree")),
        ("p\r\n\r\nq", TextOp(offset: 3, length: 0, text: "\r")),
        ("\r\r\n\n", TextOp(offset: 1, length: 1, text: "\n")),
    ])
    func editsMatchARebuild(text: String, op: TextOp) throws {
        var index = EditorLineIndex(text)
        let after = try TextOT.apply([op], to: text)
        index.apply(op, after: after)
        #expect(index == EditorLineIndex(after), "\(text.debugDescription) + \(op)")
    }

    @Test func randomEditsMatchARebuild() throws {
        var generator = SeededRandom(seed: 1170)
        let alphabet: [String] = ["a", "b", "\n", "\r", "\r\n", "é", "x\ny"]
        var text = "start\r\nmiddle\nend\r"
        var index = EditorLineIndex(text)
        for _ in 0 ..< 200 {
            let length = text.utf16.count
            let offset = Int.random(in: 0 ... length, using: &generator)
            // Never split a surrogate pair (the only multi-unit scalars here are none: é is one unit).
            let removed = Int.random(in: 0 ... min(3, length - offset), using: &generator)
            let inserted = (0 ..< Int.random(in: 0 ... 2, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! }.joined()
            let op = TextOp(offset: offset, length: removed, text: inserted)
            text = try TextOT.apply([op], to: text)
            index.apply(op, after: text)
            #expect(index == EditorLineIndex(text))
        }
    }
}
