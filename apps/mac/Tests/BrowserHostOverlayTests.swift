import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// #323: what the host tab shows over its surface.
@Suite(.timeLimit(.minutes(1))) struct BrowserHostOverlayTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    @Test func aRefusalWinsOverEveryContextState() {
        let failure = ProtocolError(code: .browserUnavailable, message: "no host")
        #expect(BrowserHostOverlayContent.of(failure: failure, contextID: nil, hadContext: false) == .unavailable(failure))
        #expect(BrowserHostOverlayContent.of(failure: failure, contextID: 3, hadContext: true) == .unavailable(failure))
    }

    @Test func noContextYetLoadsAndALostOneIsBlank() {
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: nil, hadContext: false) == .loading)
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: nil, hadContext: true) == .blank)
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: 3, hadContext: true) == .none)
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: 3, hadContext: false) == .none)
    }

    @Test func theAgentChipShowsOnlyWhileAnAgentDrivesTheTab() {
        #expect(BrowserHostOverlayContent.showsAgentChip(BrowserTab(id: Self.tab, url: "", agentActive: true)))
        #expect(!BrowserHostOverlayContent.showsAgentChip(BrowserTab(id: Self.tab, url: "", agentActive: false)))
        #expect(!BrowserHostOverlayContent.showsAgentChip(BrowserTab(id: Self.tab, url: "")))
        #expect(!BrowserHostOverlayContent.showsAgentChip(nil), "tab gone")
    }
}
