import Testing
@testable import PercolatorClient

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ObservedCellsTests {
    /// Whether what `read` reads was woken by what `change` does.
    private func wakes(_ read: @MainActor () -> Void, by change: () -> Void) -> Bool {
        let woken = Woken(read)
        change()
        return woken.value
    }

    @Test func aReaderOfOneKeyIsNotWokenByAnother() {
        let cells = ObservedCells<String, Int?>(empty: nil)
        cells.set("b", 1)
        let other = wakes({ _ = cells["a"] }, by: { cells.set("b", 2) })
        #expect(!other)
        let own = wakes({ _ = cells["b"] }, by: { cells.set("b", 3) })
        #expect(own)
    }

    @Test func anEqualWriteWakesNobody() {
        let cells = ObservedCells<String, Int?>(empty: nil)
        cells.set("a", 1)
        let equal = wakes({ _ = cells["a"] }, by: { cells.set("a", 1) })
        #expect(!equal)
    }

    @Test func aCellReadBeforeItsFirstWriteFollowsLaterWrites() {
        let cells = ObservedCells<String, Int?>(empty: nil)
        #expect(cells["a"] == nil)
        let later = wakes({ _ = cells["a"] }, by: { cells.set("a", 5) })
        #expect(later)
        #expect(cells["a"] == 5)
    }

    @Test func updateAllRecomputesEveryKnownCellAndWakesOnlyChangedOnes() {
        let cells = ObservedCells<String, Int?>(empty: nil)
        cells.set("a", 1)
        cells.set("b", 2)
        let woken = wakes({ _ = cells["a"] }, by: { cells.updateAll { $0 == "b" ? 9 : 1 } })
        #expect(!woken)
        #expect(cells["b"] == 9)
        #expect(cells.keys == ["a", "b"])
    }

    @Test func writingTheEmptyValueToAnUnreadKeyCreatesNoCell() {
        let cells = ObservedCells<String, Int?>(empty: nil)
        cells.set("a", nil)
        #expect(cells.keys.isEmpty)
    }
}
