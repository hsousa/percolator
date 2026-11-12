import PercolatorClient
import PercolatorUI
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BrowserHostStateTests {
    @Test func theChipNamesARemoteHostAndNeverThisMac() {
        #expect(BrowserHostChip.label(ref: .remote("studio"), name: "Studio") == "Studio")
        #expect(BrowserHostChip.label(ref: .local, name: "This Mac") == nil)
    }

    /// Edge: an empty or whitespace name still gets a chip (the host ref), never a blank pill.
    @Test func aBlankNameFallsBackToTheRef() {
        #expect(BrowserHostChip.label(ref: .remote("studio"), name: "  ") == "studio")
    }

    @Test func onlyAReconnectingHostIsReconnecting() {
        #expect(HostStateModel.offline(attempt: 1, name: "S").isReconnecting)
        #expect(!HostStateModel.offline(attempt: 0, name: "S").isReconnecting)
        #expect(!HostStateModel.none.isReconnecting)
        #expect(!HostStateModel.awaitingApproval(code: "1", name: "S").isReconnecting)
    }
}
