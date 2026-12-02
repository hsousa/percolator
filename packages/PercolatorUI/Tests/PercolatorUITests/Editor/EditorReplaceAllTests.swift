import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The find bar's Replace All as one edit (#1171): the ranges it found (against the text before) become one op batch,
/// each op against the text the ones before it left, so `TextOT.apply` of the batch is the replaced text.
@Suite(.timeLimit(.minutes(1))) struct EditorReplaceAllTests {
    private func replaced(_ text: String, _ ranges: [NSRange], with replacements: [String]) throws -> (ops: [TextOp], text: String) {
        let ops = EditorReplaceAll.ops(ranges: ranges, replacements: replacements, in: text as NSString)
        return (ops, try TextOT.apply(ops, to: text))
    }

    @Test func everyMatchBecomesOneOpShiftedByTheOnesBefore() throws {
        let result = try replaced("a x b x c x", [NSRange(location: 2, length: 1), NSRange(location: 6, length: 1),
                                                  NSRange(location: 10, length: 1)], with: ["yy", "yy", "yy"])
        #expect(result.ops == [TextOp(offset: 2, length: 1, text: "yy"), TextOp(offset: 7, length: 1, text: "yy"),
                               TextOp(offset: 12, length: 1, text: "yy")])
        #expect(result.text == "a yy b yy c yy")
    }

    @Test func rangesInAnyOrderApplyInTextOrder() throws {
        let result = try replaced("abcabc", [NSRange(location: 3, length: 3), NSRange(location: 0, length: 3)], with: ["1", "22"])
        #expect(result.ops == [TextOp(offset: 0, length: 3, text: "22"), TextOp(offset: 2, length: 3, text: "1")])
        #expect(result.text == "221")
    }

    /// A regex whose matches overlap (or an empty match inside one) keeps the first; the rest are dropped, never misapplied.
    @Test func anOverlappingRangeIsDropped() throws {
        let result = try replaced("aaaa", [NSRange(location: 0, length: 2), NSRange(location: 1, length: 2),
                                           NSRange(location: 2, length: 2)], with: ["b", "c", "d"])
        #expect(result.ops == [TextOp(offset: 0, length: 2, text: "b"), TextOp(offset: 1, length: 2, text: "d")])
        #expect(result.text == "bd")
    }

    /// Empty matches (`^` in a regex) insert at their point; two at one point keep the first.
    @Test func emptyMatchesInsert() throws {
        let result = try replaced("a\nb", [NSRange(location: 0, length: 0), NSRange(location: 2, length: 0),
                                           NSRange(location: 2, length: 0)], with: ["> ", "> ", "x"])
        #expect(result.text == "> a\n> b")
        #expect(result.ops.count == 2)
    }

    @Test func surrogatePairsCountAsTwoUnits() throws {
        // "😀" is two UTF-16 units: offsets after it and the replacement's own length are in units, never characters.
        let result = try replaced("😀x😀x", [NSRange(location: 2, length: 1), NSRange(location: 5, length: 1)], with: ["🎉", "🎉"])
        #expect(result.ops == [TextOp(offset: 2, length: 1, text: "🎉"), TextOp(offset: 6, length: 1, text: "🎉")])
        #expect(result.text == "😀🎉😀🎉")
    }

    @Test func aRangeSplittingASurrogatePairOrOutOfBoundsIsDropped() throws {
        let result = try replaced("😀x", [NSRange(location: 1, length: 1), NSRange(location: 2, length: 1),
                                         NSRange(location: 3, length: 4)], with: ["?", "y", "z"])
        #expect(result.ops == [TextOp(offset: 2, length: 1, text: "y")])
        #expect(result.text == "😀y")
    }

    /// AppKit may pass one string for every range.
    @Test func oneReplacementServesEveryRange() throws {
        let result = try replaced("x-x", [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)], with: ["z"])
        #expect(result.text == "z-z")
    }

    @Test func aReplacementLeavingTheTextAsItWasIsNoOp() throws {
        let result = try replaced("x-y", [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)], with: ["x", "Y"])
        #expect(result.ops == [TextOp(offset: 2, length: 1, text: "Y")])
    }
}
