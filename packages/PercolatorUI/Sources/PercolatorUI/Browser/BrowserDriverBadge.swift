import Foundation
import PercolatorProtocol

/// What a page says about the agent driving it (#1679): shown exactly while `BrowserTab.driver` is there.
public struct BrowserDriverBadge: Equatable, Sendable {
    /// The agent the badge opens; nil when the daemon can't name it, or the session no longer has it.
    public let agent: AgentID?
    /// As the agent's tab is titled; nil without `agent`.
    public let name: String?

    /// Nil: nobody drives `tab` (also a tab that is gone).
    public init?(tab: BrowserTab?, session: Session, providers: [ProviderInfo]) {
        guard let driver = tab?.driver else { return nil }
        agent = driver.agentID.flatMap { id in session.agents.contains { $0.id == id } ? id : nil }
        name = agent.map { TabPresentation(surface: .agent($0), session: session, providers: providers).title }
    }

    public var title: String {
        name.map { String(localized: "\($0) is driving this page", bundle: #bundle) }
            ?? String(localized: "An agent is driving this page", bundle: #bundle)
    }

    /// Black text on an accent colour of these sRGB components: from orange and green up, where white falls under 3:1.
    /// Blue and graphite keep the system's white.
    public static func prefersDarkText(red: Double, green: Double, blue: Double) -> Bool {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) > 0.3
    }
}
