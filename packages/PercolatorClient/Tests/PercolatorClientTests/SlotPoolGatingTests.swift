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
}
