import Foundation
import PercolatorProtocol

/// What Percolator's section says on an issue's page (#1707, ADR 0073): the state `helpers/issue-section/section.js` draws.
/// Pure. The page can read it, so nothing goes in but what the section shows.
struct BrowserIssueSection: Encodable, Equatable, Sendable {
    struct Shown: Encodable, Equatable, Sendable {
        var name: String
        var status: String
        /// The branch.
        var detail: String?
        var outcome: String?
        /// How many other sessions are on the issue.
        var more: String?
        /// The tab belongs to this session: nothing to show, so no button.
        var own: Bool?
    }

    /// `WorkItem.key`.
    var issue: String
    /// Nil: Start Session.
    var session: Shown?

    /// Longest text of one line, in bytes: the whole stays under the host's 4096, escaped.
    static let maxText = 300

    /// `tabSession` holds the tab: when it is itself on the issue it is the one shown (as `WorkItemOffer`), else the most
    /// recently active one (`Sequence.onWorkItems`). `sessions` = the host's.
    init(_ item: WorkItem, in tabSession: Session, among sessions: some Sequence<Session>) {
        issue = item.key
        let onIssue = sessions.filter { $0.workItem?.isSameItem(as: item) == true }.onWorkItems
        let own = tabSession.workItem?.isSameItem(as: item) == true
        guard let session = own ? tabSession : onIssue.first else { return }
        let others = onIssue.count { $0.id != session.id }
        self.session = Shown(
            name: Self.cut(session.name), status: Self.status(of: session), detail: Self.branch(of: session).map(Self.cut),
            outcome: session.outcome.map(Self.words).map(Self.cut),
            more: others == 0 ? nil : others == 1 ? "1 more session" : "\(others) more sessions", own: own ? true : nil)
    }

    /// The JSON the host hands the script.
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The sidebar's words (`StatusGlyphStyle`).
    static func status(of session: Session) -> String {
        if let pending = session.firstPendingRequest?.request {
            return pending.kind == .question ? "Waiting for an answer" : "Waiting for approval"
        }
        return switch session.status {
        case .creating: "Creating"
        case .idle, .archived: "Idle"
        case .running: "Working"
        case .waiting: "Waiting for you"
        case .stopped: "Stopped"
        case .missing: "Workspace missing"
        }
    }

    private static func branch(of session: Session) -> String? {
        if let branch = session.git?.branch { return branch }
        if case .worktree(_, let branch, _, _) = session.workspace { return branch }
        return nil
    }

    private static func words(_ outcome: SessionOutcome) -> String {
        if outcome.isInferred { return "\(outcome.summary) (inferred: the agent didn't report)" }
        let state = switch outcome.state {
        case .done: "Done"
        case .blocked: "Blocked"
        case .failed: "Failed"
        case .handoff: "Your turn"
        }
        return outcome.summary.isEmpty ? state : "\(state): \(outcome.summary)"
    }

    /// `text` on one line, at most `maxText` bytes of whole characters.
    private static func cut(_ text: String) -> String {
        var (kept, bytes) = ("", 0)
        for character in text {
            // Control characters escape to six bytes each.
            let character = character.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } ? " " : character
            bytes += character.utf8.count
            if bytes > maxText { return kept + "…" }
            kept.append(character)
        }
        return kept
    }
}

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
                    session: session.id, url: tab.url, item: item, state: BrowserIssueSection(item, in: session, among: sessions))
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
    var state: BrowserIssueSection
}
