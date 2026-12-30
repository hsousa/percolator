import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a page says about who has it: the agent driving it (#1679), shown exactly while `BrowserTab.driver` is there, or the
/// person holding it (#1680), shown until they hand it back.
public struct BrowserDriverBadge: Equatable, Sendable {
    /// The agent the badge opens; nil when the daemon can't name it, or the session no longer has it.
    public let agent: AgentID?
    /// As the agent's tab is titled; nil without `agent`.
    public let name: String?
    /// The person holds the page: the badge offers Hand Back, else Take Over.
    public let isHeld: Bool

    /// Nil: nobody drives `tab` (also a tab that is gone).
    public init?(tab: BrowserTab?, session: Session, providers: [ProviderInfo]) {
        isHeld = tab?.held == true
        guard !isHeld, let driver = tab?.driver else {
            guard isHeld else { return nil }
            (agent, name) = (nil, nil)
            return
        }
        agent = driver.agentID.flatMap { id in session.agents.contains { $0.id == id } ? id : nil }
        name = agent.map { TabPresentation(surface: .agent($0), session: session, providers: providers).title }
    }

    /// The badge of `key`'s tab as `store` has it now.
    @MainActor public init?(key: BrowserTabKey, store: DaemonStore) {
        guard let session = store.session(key.session) else { return nil }
        self.init(tab: session.browserTabs?.first { $0.id == key.tab }, session: session, providers: store.providers)
    }

    public var systemImage: String { isHeld ? "hand.raised.fill" : "cursorarrow.motionlines" }

    public var title: String {
        if isHeld { return String(localized: "You have this page", bundle: #bundle) }
        return name.map { String(localized: "\($0) is driving this page", bundle: #bundle) }
            ?? String(localized: "An agent is driving this page", bundle: #bundle)
    }

    /// The button that takes the page from the agent, or gives it back.
    public var action: String {
        isHeld ? String(localized: "Hand Back", bundle: #bundle) : String(localized: "Take Over", bundle: #bundle)
    }

    public var actionHelp: String {
        isHeld ? String(localized: "Let agents use this page again", bundle: #bundle)
            : String(localized: "Keep agents from using this page until you hand it back", bundle: #bundle)
    }

    /// Black text on an accent colour of these sRGB components: from orange and green up, where white falls under 3:1.
    /// Blue and graphite keep the system's white.
    public static func prefersDarkText(red: Double, green: Double, blue: Double) -> Bool {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) > 0.3
    }
}
