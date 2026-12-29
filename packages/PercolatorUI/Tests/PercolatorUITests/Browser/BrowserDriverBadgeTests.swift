import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1679: the badge over a page an agent drives.
@Suite(.timeLimit(.minutes(1))) struct BrowserDriverBadgeTests {
    static let host = TabPresentationTests.host
    static let providers = [ProviderInfo(id: .claude, displayName: "Claude", available: true)]

    private func badge(_ driver: BrowserDriver?, agentActive: Bool? = nil, in session: Session) -> BrowserDriverBadge? {
        let tab = BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "u", agentActive: agentActive, driver: driver)
        return BrowserDriverBadge(tab: tab, session: session, providers: Self.providers)
    }

    @Test func itNamesTheAgentAsItsTabDoes() {
        var session = TabPresentationTests.session()
        let agent = session.agents[0].id
        #expect(badge(BrowserDriver(agentID: agent), in: session)?.title == "Claude is driving this page")
        session.agents[0].name = "Reviewer"
        let named = badge(BrowserDriver(agentID: agent), in: session)
        #expect(named?.title == "Reviewer is driving this page" && named?.agent == agent)
    }

    @Test func anUnknownAgentIsAnAgentAndOpensNothing() {
        let session = TabPresentationTests.session()
        for driver in [BrowserDriver(), BrowserDriver(agentID: AgentID(host: Self.host, local: "gone"))] {
            let unknown = badge(driver, in: session)
            #expect(unknown?.title == "An agent is driving this page" && unknown?.agent == nil)
        }
    }

    /// `agentActive` alone (the agent acted here last, its turn is over) shows nothing.
    @Test func nobodyDrivingShowsNothing() {
        let session = TabPresentationTests.session()
        #expect(badge(nil, agentActive: true, in: session) == nil)
        #expect(BrowserDriverBadge(tab: nil, session: session, providers: []) == nil)
    }

    @Test func theTextReadsOnEveryAccent() {
        #expect(BrowserDriverBadge.prefersDarkText(red: 1, green: 0.78, blue: 0))
        #expect(!BrowserDriverBadge.prefersDarkText(red: 0, green: 0.48, blue: 1))
        #expect(BrowserDriverBadge.prefersDarkText(red: 0.97, green: 0.51, blue: 0.11), "orange")
        #expect(BrowserDriverBadge.prefersDarkText(red: 0.38, green: 0.73, blue: 0.27), "green")
        #expect(!BrowserDriverBadge.prefersDarkText(red: 0.55, green: 0.55, blue: 0.55), "graphite")
    }
}
