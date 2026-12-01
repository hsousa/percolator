import PercolatorClient
import PercolatorUI
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BrowserHostStateTests {
    @Test func onlyAReconnectingHostIsReconnecting() {
        #expect(HostStateModel.offline(attempt: 1, name: "S").isReconnecting)
        #expect(!HostStateModel.offline(attempt: 0, name: "S").isReconnecting)
        #expect(!HostStateModel.none.isReconnecting)
        #expect(!HostStateModel.awaitingApproval(code: "1", name: "S").isReconnecting)
    }
}
