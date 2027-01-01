import Foundation
import PercolatorProtocol

extension StateStore {
    /// The section of each of `tabs` whose page is a GitHub issue's, with the tab's session, in one actor turn (#1707); empty while
    /// `browser.issueSection` is off. Only GitHub: the one site with a script (`helpers/issue-section/`).
    func issueSections(of tabs: Set<BrowserTabID>) -> [BrowserTabID: BrowserTabSection] {
        guard !tabs.isEmpty, hostSettings?.browserIssueSection ?? true else { return [:] }
        var sections: [BrowserTabID: BrowserTabSection] = [:]
        var onWorkItems: [Session]?
        for session in allSessions where session.status != .archived {
            for tab in session.browserTabs ?? [] where tabs.contains(tab.id) {
                guard let item = WorkItemRecognizer.item(for: tab.url), item.tracker == .github else { continue }
                let sessions = onWorkItems ?? sessionsOnWorkItems
                onWorkItems = sessions
                sections[tab.id] = BrowserTabSection(
                    session: session.id, url: tab.url, item: item, state: IssueSection(item, in: session, among: sessions))
            }
        }
        return sections
    }
}

struct BrowserTabSection: Equatable, Sendable {
    /// The tab's.
    var session: SessionID
    var url: String
    var item: WorkItem
    var state: IssueSection
}
