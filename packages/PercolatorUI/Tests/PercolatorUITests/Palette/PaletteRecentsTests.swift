import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PaletteRecentsTests {
    static let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func aPickGoesFirstAndCountsUp() {
        var recents = PaletteRecents()
        recents.record("a", at: Self.now)
        recents.record("b", at: Self.now)
        recents.record("a", at: Self.now)
        #expect(recents.ids == ["a", "b"])
        #expect(recents.usage(at: Self.now)["a"] == 2)
        #expect(recents.usage(at: Self.now)["b"] == 1)
    }

    @Test func countsHalveEveryFourteenDays() {
        var recents = PaletteRecents()
        recents.record("a", at: Self.now)
        let later = Self.now.addingTimeInterval(SlashCommandUse.halfLife)
        #expect(recents.usage(at: later)["a"] == 0.5)
    }

    @Test func keepsTheNewestHundred() {
        var recents = PaletteRecents()
        for index in 0 ..< 105 { recents.record("id-\(index)", at: Self.now) }
        #expect(recents.entries.count == PaletteRecents.maxEntries)
        #expect(recents.ids.first == "id-104")
        #expect(!recents.ids.contains("id-4"))
    }

    @Test func emptyAndOversizedIDsAreNotKept() {
        var recents = PaletteRecents()
        recents.record("", at: Self.now)
        recents.record(String(repeating: "x", count: PaletteRecents.maxIDBytes + 1), at: Self.now)
        #expect(recents.entries.isEmpty)
    }

    @Test func roundTripsThroughItsEncoding() {
        var recents = PaletteRecents()
        recents.record("a", at: Self.now)
        recents.record("b", at: Self.now)
        #expect(PaletteRecents(data: recents.encoded()) == recents)
    }

    @Test func garbageOrNothingReadsEmpty() {
        #expect(PaletteRecents(data: nil).entries.isEmpty)
        #expect(PaletteRecents(data: Data("not json".utf8)).entries.isEmpty)
        #expect(PaletteRecents(data: Data(#"{"id":"a"}"#.utf8)).entries.isEmpty)
    }

    @Test func badEntriesAndDuplicatesAreDroppedAlone() {
        let json = #"""
        [{"id":"a","use":{"score":2,"at":"2033-05-18T03:33:20.000Z"}},
         {"id":"b","use":{"score":-1,"at":"2033-05-18T03:33:20.000Z"}},
         {"id":7},
         {"id":"a","use":{"score":9,"at":"2033-05-18T03:33:20.000Z"}},
         {"id":"c","use":{"score":1,"at":"2033-05-18T03:33:20Z"}}]
        """#
        let recents = PaletteRecents(data: Data(json.utf8))
        #expect(recents.ids == ["a", "c"])
        #expect(recents.usage(at: Self.now)["a"] == 2)
    }

    @Test func aLongerStoredListIsCut() {
        let entries = (0 ..< 120).map { PaletteRecents.Entry(id: "id-\($0)", use: SlashCommandUse(score: 1, at: Self.now)) }
        let data = (try? PercolatorJSON.encoder().encode(entries)) ?? Data()
        #expect(PaletteRecents(data: data).entries.count == PaletteRecents.maxEntries)
    }
}
