import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct WindowTargetTests {
    typealias C = WindowCandidate

    @Test func theKeyWindowWinsOverEarlierOnes() {
        #expect(C.target(in: [C(), C(isKey: true), C(isMain: true)]) == 1)
    }

    @Test func theMainWindowIsNextThenAnyOnScreen() {
        #expect(C.target(in: [C(), C(isMain: true)]) == 1)
        #expect(C.target(in: [C(isMiniaturized: true), C()]) == 1)
    }

    @Test func aMinimisedWindowIsUsedWhenItIsTheOnlyOne() {
        #expect(C.target(in: [C(isVisible: false, isMiniaturized: true)]) == 0)
    }

    @Test func closedAndNonMainWindowsAreSkipped() {
        #expect(C.target(in: [C(isVisible: false), C(canBecomeMain: false, isKey: true)]) == nil)
        #expect(C.target(in: []) == nil)
        #expect(C.target(in: [C(isKey: true, isVisible: false), C()]) == 1)
    }
}
