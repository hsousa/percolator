import Foundation
import Testing
@testable import PercolatorCore

/// Where output switches to the alternate screen (#1386): the mirror formats the primary just before it.
@Suite(.timeLimit(.minutes(1))) struct AltScreenEntryScannerTests {
    static let esc = "\u{1B}"

    func entries(_ chunks: [String]) -> [[Int]] {
        var scanner = AltScreenEntryScanner()
        return chunks.map { scanner.entries(in: Array($0.utf8)) }
    }

    @Test func findsTheFinalByteOfEachAlternateScreenMode() {
        let e = Self.esc
        for mode in ["47", "1047", "1049"] {
            let text = "ab\(e)[?\(mode)hcd"
            #expect(entries([text]) == [[Array(text.utf8).firstIndex(of: UInt8(ascii: "h"))!]], "mode \(mode)")
        }
        #expect(entries(["\(e)[?1;1049h"]) == [[9]], "among other modes")
        #expect(entries(["\(e)[?1049h\(e)[?1049h"]).first?.count == 2)
    }

    @Test func ignoresEverythingElse() {
        let e = Self.esc
        #expect(entries(["\(e)[?1049l"]) == [[]], "leaving")
        #expect(entries(["\(e)[1049h"]) == [[]], "not private (ANSI mode 1049)")
        #expect(entries(["\(e)[?10490h", "\(e)[?2004h", "\(e)[?104h"]) == [[], [], []])
        #expect(entries(["\(e)[?1049 h"]) == [[]], "an intermediate byte")
        #expect(entries(["\(e)]0;\(e)[?1049h"]).first?.count == 1, "an ESC inside an OSC starts over")
        #expect(entries(["\(e)[?10\u{18}49h"]) == [[]], "CAN cancels the sequence")
    }

    @Test func anEscapeInsideASequenceStartsANewOne() {
        let e = Self.esc
        #expect(entries(["\(e)[?2004\(e)[?1049h"]) == [[14]])
    }

    /// C0 controls inside a CSI run without ending it (as in a terminal's parser).
    @Test func controlsInsideASequenceDoNotEndIt() {
        let e = Self.esc
        #expect(entries(["\(e)[?10\r49h"]) == [[8]])
    }

    @Test func spansChunkBoundaries() {
        let e = Self.esc
        #expect(entries(["x\(e)", "[?10", "49h"]) == [[], [], [2]])
        #expect(entries(["\(e)[", "?1049", "h"]) == [[], [], [0]])
    }

    @Test func boundsLongParameterStrings() {
        let e = Self.esc
        let long = String(repeating: "1;", count: AltScreenEntryScanner.maxParameterBytes)
        #expect(entries(["\(e)[?\(long)1049h"]) == [[]])
        #expect(entries(["\(e)[?\(long)1049h\(e)[?1049h"]).first?.count == 1, "the next sequence is found again")
    }
}
