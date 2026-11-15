import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// `TranscriptRows` (#628): an array in 64-row chunks.
@Suite(.timeLimit(.minutes(1))) struct TranscriptRowsTests {
    static func row(_ index: Int) -> TranscriptRow { .text(id: "r\(index)", text: "\(index)", isStreaming: false) }

    @Test func appendsTruncatesAndIndexesAcrossChunks() {
        let all = (0 ..< 200).map(Self.row)
        var rows = TranscriptRows(all)
        #expect(Array(rows) == all)
        #expect(rows.count == 200 && rows[64] == Self.row(64) && rows[199] == Self.row(199))
        // Cut inside a chunk, at a chunk's end, then to nothing; append after each.
        for keep in [130, 128, 64, 1, 0] {
            rows.truncate(to: keep)
            #expect(Array(rows) == Array(all.prefix(keep)))
            rows.append(Self.row(999))
            #expect(rows.last == Self.row(999) && rows.count == keep + 1)
            rows.truncate(to: keep)
        }
        rows.truncate(to: 5)
        #expect(rows.isEmpty)
        let literal: TranscriptRows = [Self.row(1), Self.row(2)]
        #expect(Array(literal) == [Self.row(1), Self.row(2)])
    }

    @Test func aWriteDropsTheChangeHint() {
        var rows = TranscriptRows((0 ..< 3).map(Self.row))
        rows.generation = 7
        rows.changes = TranscriptRowChanges(previous: 6, stablePrefix: 2, changed: [])
        let handedOut = rows
        rows[1] = Self.row(42)
        #expect(rows.generation == 0 && rows.changes == nil)
        // The copy handed out before the write keeps its rows and hint.
        #expect(handedOut[1] == Self.row(1) && handedOut.generation == 7)
    }
}
