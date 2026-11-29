import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing

/// Clients meter only the pools that gate admission (#746); they can't import `Slots`, so the Client keeps a copy of the
/// list that must match the gate's.
@Suite(.timeLimit(.minutes(1))) struct SlotGatingPoolsTests {
    @Test func theClientsGatingPoolsAreTheMemoryGatesPools() {
        #expect(SlotPool.gatingPools == Set(SlotsPools.memoryGated))
        #expect(SlotPool(name: "xcode", budget: 4, used: 0).gatesAdmission)
        #expect(!SlotPool(name: SlotsPools.tests, budget: SlotsPools.maxBudget, used: 0).gatesAdmission)
        #expect(!SlotPool(name: "screen", budget: 1, used: 0).gatesAdmission)
    }
}
