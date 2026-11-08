import PercolatorClient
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

    /// A page's failure text reads the connection's name when the failure shows: a rename since the page was made
    /// counts, a blank name falls back to the ref, and This Mac has none.
    @MainActor @Test func thePageHostNameIsReadAtFailureTime() {
        let name = Locked("Studio")
        let hostName = BrowserHostChip.pageHostName(ref: .remote("studio")) { name.withLock { $0 } }
        #expect(hostName() == "Studio")
        name.withLock { $0 = "Lab" }
        #expect(hostName() == "Lab")
        name.withLock { $0 = " " }
        #expect(hostName() == "studio")
        #expect(BrowserHostChip.pageHostName(ref: .local) { "This Mac" }() == nil)
    }

    @Test func theBannerSpeaksOnlyWhileAHostReconnects() {
        #expect(BrowserHostBanner.message(.offline(attempt: 2, name: "Studio")) == "Studio is offline. Reconnecting…")
        #expect(BrowserHostBanner.message(.none) == nil)
        // First connect (attempt 0) and the pairing/auth states are the host state page's job, not a banner's.
        #expect(BrowserHostBanner.message(.offline(attempt: 0, name: "Studio")) == nil)
        #expect(BrowserHostBanner.message(.pairingDenied(name: "Studio")) == nil)
    }

    @Test func onlyAReconnectingHostIsReconnecting() {
        #expect(HostStateModel.offline(attempt: 1, name: "S").isReconnecting)
        #expect(!HostStateModel.offline(attempt: 0, name: "S").isReconnecting)
        #expect(!HostStateModel.none.isReconnecting)
        #expect(!HostStateModel.awaitingApproval(code: "1", name: "S").isReconnecting)
    }
}
