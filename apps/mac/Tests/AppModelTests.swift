import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct AppModelTests {
    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")

    @Test func aRequestedSelectionIsTakenExactlyOnce() {
        let model = AppModel()
        model.requestSelection(Self.id)
        #expect(model.takePendingSelection() == Self.id)
        #expect(model.takePendingSelection() == nil)
    }

    @Test func aNewRequestReplacesAnUntakenOne() {
        let model = AppModel()
        let other = SessionID(host: HostID(rawValue: "h"), local: "t")
        model.requestSelection(Self.id)
        model.requestSelection(other)
        #expect(model.takePendingSelection() == other)
    }
}
