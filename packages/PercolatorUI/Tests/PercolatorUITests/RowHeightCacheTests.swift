import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct RowHeightCacheTests {
    private func item(_ id: String = "a", _ body: String = "x") -> TranscriptItem {
        .row(.text(id: id, text: body, isStreaming: false))
    }

    @Test func hitAndMiss() {
        var cache = RowHeightCache()
        #expect(cache.height(for: item(), width: 500) == nil)
        cache.store(80, for: item(), width: 500)
        #expect(cache.height(for: item(), width: 500) == 80)
        #expect(cache.height(for: item("b"), width: 500) == nil)
    }

    @Test func widthIsRoundedToWholePoints() {
        var cache = RowHeightCache()
        cache.store(80, for: item(), width: 500.2)
        #expect(cache.height(for: item(), width: 499.8) == 80)
        #expect(cache.height(for: item(), width: 501) == nil)
    }

    @Test func missesAfterContentChange() {
        var cache = RowHeightCache()
        cache.store(80, for: item("a", "short"), width: 500)
        #expect(cache.height(for: item("a", "short and longer"), width: 500) == nil)
    }

    @Test func invalidateAndPrune() {
        var cache = RowHeightCache()
        cache.store(10, for: item("a"), width: 500)
        cache.store(20, for: item("b"), width: 500)
        cache.store(30, for: item("c"), width: 500)
        cache.invalidate(id: "a")
        #expect(cache.height(for: item("a"), width: 500) == nil)
        cache.prune(keeping: ["c"])
        #expect(cache.height(for: item("b"), width: 500) == nil)
        #expect(cache.height(for: item("c"), width: 500) == 30)
        #expect(cache.count == 1)
    }

    @Test func rejectsOutOfRangeHeights() {
        var cache = RowHeightCache()
        cache.store(0, for: item(), width: 500)
        cache.store(-5, for: item(), width: 500)
        cache.store(200_000, for: item(), width: 500)
        cache.store(.nan, for: item(), width: 500)
        cache.store(.infinity, for: item(), width: 500)
        #expect(cache.height(for: item(), width: 500) == nil)
        cache.store(100_000, for: item(), width: 500)
        #expect(cache.height(for: item(), width: 500) == 100_000)
    }

    @Test func hugeAndNonFiniteWidthsDoNotTrap() {
        var cache = RowHeightCache()
        for width in [1e300, -1e300, .infinity, .nan] {
            cache.store(10, for: item(), width: width)
            _ = cache.height(for: item(), width: width)
        }
        cache.store(10, for: item(), width: 500)
        #expect(cache.height(for: item(), width: 500) == 10)
    }

    @Test func versionOverloadsMatchItemLookups() {
        var cache = RowHeightCache()
        let one = item("a", "one")
        cache.store(33, forID: "a", version: one.contentVersion, width: 400)
        #expect(cache.height(for: one, width: 400) == 33)
        #expect(cache.height(forID: "a", version: one.contentVersion, width: 400) == 33)
        #expect(cache.height(forID: "a", version: one.contentVersion &+ 1, width: 400) == nil)
    }

    @Test func storeReplacesStaleVersion() {
        var cache = RowHeightCache()
        cache.store(10, for: item("a", "one"), width: 500)
        cache.store(40, for: item("a", "one two"), width: 500)
        #expect(cache.height(for: item("a", "one two"), width: 500) == 40)
        #expect(cache.count == 1)
    }
}
