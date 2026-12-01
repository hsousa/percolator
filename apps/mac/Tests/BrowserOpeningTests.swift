import Foundation
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct BrowserOpeningTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let agent = AgentID(host: host, local: "a")

    @Test func aNewTabOpensBesideTheFocusedBrowserTab() {
        let layout = SessionLayout(main: [.agent(Self.agent), .browser(Self.tab)])
        #expect(BrowserOpening.region(beside: .browser(Self.tab), in: layout) == .main)
        #expect(BrowserOpening.region(beside: .browser(Self.tab), in: SessionLayout(side: [.browser(Self.tab)])) == .side)
    }

    @Test func otherwiseTheDaemonsDefaultApplies() {
        let layout = SessionLayout(main: [.agent(Self.agent)])
        #expect(BrowserOpening.region(beside: .agent(Self.agent), in: layout) == nil)
        #expect(BrowserOpening.region(beside: nil, in: layout) == nil)
        #expect(BrowserOpening.region(beside: .browser(Self.tab), in: layout) == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserAddressFocusTests {
    @Test func onlyABlankTabFocusesTheField() {
        let tab = BrowserOpeningTests.tab
        #expect(BrowserDaemonTabURL.shouldFocusAddress(BrowserTab(id: tab, url: "")))
        #expect(BrowserDaemonTabURL.shouldFocusAddress(BrowserTab(id: tab, url: "about:blank")))
        #expect(BrowserDaemonTabURL.shouldFocusAddress(nil))
        #expect(!BrowserDaemonTabURL.shouldFocusAddress(BrowserTab(id: tab, url: "https://a.test")))
    }
}
