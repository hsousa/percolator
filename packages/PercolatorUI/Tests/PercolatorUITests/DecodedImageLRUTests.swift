import Testing
@testable import PercolatorUI

/// `DecodedImageLRU`: the store behind `ProjectIconImages` keeps every entry until `capacity` is passed, then drops the
/// least recently used one; never evicts on its own (NSCache did, #593).
@Suite(.timeLimit(.minutes(1))) struct DecodedImageLRUTests {
    @Test func keepsEveryEntryUpToTheCapacity() {
        var lru = DecodedImageLRU<Int>(capacity: 3)
        lru.insert(1, for: "a")
        lru.insert(2, for: "b")
        lru.insert(3, for: "c")
        #expect(lru.value(for: "a") == 1)
        #expect(lru.value(for: "b") == 2)
        #expect(lru.value(for: "c") == 3)
        #expect(lru.count == 3)
    }

    @Test func passingTheCapacityDropsTheLeastRecentlyUsed() {
        var lru = DecodedImageLRU<Int>(capacity: 2)
        lru.insert(1, for: "a")
        lru.insert(2, for: "b")
        #expect(lru.value(for: "a") == 1)  // "a" used: "b" is now the oldest
        lru.insert(3, for: "c")
        #expect(lru.value(for: "b") == nil)
        #expect(lru.value(for: "a") == 1)
        #expect(lru.value(for: "c") == 3)
        #expect(lru.count == 2)
    }

    @Test func replacingAKeyKeepsOneEntryAndRefreshesIt() {
        var lru = DecodedImageLRU<Int>(capacity: 2)
        lru.insert(1, for: "a")
        lru.insert(2, for: "b")
        lru.insert(10, for: "a")
        #expect(lru.count == 2)
        lru.insert(3, for: "c")
        #expect(lru.value(for: "a") == 10)
        #expect(lru.value(for: "b") == nil)
    }

    @Test func aMissChangesNothing() {
        var lru = DecodedImageLRU<Int>(capacity: 1)
        lru.insert(1, for: "a")
        #expect(lru.value(for: "x") == nil)
        #expect(lru.value(for: "a") == 1)
        #expect(lru.count == 1)
    }

    @Test func aCapacityBelowOneStillKeepsTheNewestEntry() {
        var lru = DecodedImageLRU<Int>(capacity: 0)
        lru.insert(1, for: "a")
        lru.insert(2, for: "b")
        #expect(lru.value(for: "a") == nil)
        #expect(lru.value(for: "b") == 2)
    }
}
