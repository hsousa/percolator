import PercolatorClient
import PercolatorProtocol
import Testing

/// Only pools that gate admission get a meter (#746); the list matches xcslot's gate (Core `SlotGatingPoolsTests`).
@Suite(.timeLimit(.minutes(1))) struct SlotPoolGatingTests {
    @Test func xcodeAndVMGateAdmissionOtherPoolsDont() {
        #expect(SlotPool(name: "xcode", budget: 4, used: 0).gatesAdmission)
        #expect(SlotPool(name: "vm", budget: 2, used: 2).gatesAdmission)
        for name in ["tests", "screen", "android", ""] {
            #expect(!SlotPool(name: name, budget: 1, used: 0).gatesAdmission, "\(name) gates admission")
        }
    }

    /// A run heavier than the budget runs alone (`xcslot run --weight 64`): the pool reads full, never past it (#1303).
    @Test func shownUsedNeverPassesTheBudget() {
        #expect(SlotPool(name: "xcode", budget: 3, used: 64).shownUsed == 3)
        #expect(SlotPool(name: "xcode", budget: 3, used: 3).shownUsed == 3)
        #expect(SlotPool(name: "xcode", budget: 3, used: 2).shownUsed == 2)
        #expect(SlotPool(name: "xcode", budget: 0, used: 1).shownUsed == 1, "no budget to cap against")
    }

    /// Settings offers builds and test runs up to twice xcslot's default builds, at least 4 (#1562).
    @Test(arguments: [(0, 4), (8, 4), (12, 4), (18, 6), (32, 10)])
    func theBudgetCeilingFollowsTheCores(_ cores: Int, _ ceiling: Int) {
        #expect(SlotPool.budgetCeiling(cores: cores) == ceiling)
    }
}
