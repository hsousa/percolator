import Foundation

/// What Percolator's section says on an issue's page (#1707, ADR 0073): the state `helpers/issue-section/section.js` draws, made
/// by the daemon for its browser and by the Mac app for other browsers' extensions (#1709). Not part of the daemon's wire.
/// Pure. The page can read it, so nothing goes in but what the section shows.
public struct IssueSection: Codable, Equatable, Sendable {
    public struct Shown: Codable, Equatable, Sendable {
        public var name: String
        public var status: String
        /// The branch.
        public var detail: String?
        public var outcome: String?
        /// How many other sessions are on the issue.
        public var more: String?
        /// The tab belongs to this session: nothing to show, so no button.
        public var own: Bool?

        public init(name: String, status: String, detail: String? = nil, outcome: String? = nil, more: String? = nil, own: Bool? = nil) {
            self.name = name
            self.status = status
            self.detail = detail
            self.outcome = outcome
            self.more = more
            self.own = own
        }
    }

    /// `WorkItem.key`.
    public var issue: String
    /// Nil: Start Session.
    public var session: Shown?
    /// The app an extension asks isn't running: only Open in Percolator (#1709).
    public var closed: Bool?
    /// A line about the extension itself (#1709).
    public var notice: String?

    /// Longest text of one line, in bytes: the whole stays under the host's 4096, escaped.
    public static let maxText = 300

    /// `tabSession` holds the tab: when it is itself on the issue it is the one shown (as `WorkItemOffer`), else the most
    /// recently active one (`Sequence.onWorkItems`). `sessions` = the host's, or every host's for an extension, which has no
    /// `tabSession`; `isOffline`: on a host that isn't connected, so what it does now is unknown.
    public init(
        _ item: WorkItem, in tabSession: Session?, among sessions: some Sequence<Session>, isOffline: (Session) -> Bool = { _ in false }
    ) {
        issue = item.key
        let onIssue = sessions.filter { $0.workItem?.isSameItem(as: item) == true }.onWorkItems
        let own = tabSession?.workItem?.isSameItem(as: item) == true
        guard let session = own ? tabSession : onIssue.first else { return }
        let others = onIssue.count { $0.id != session.id }
        self.session = Shown(
            name: Self.cut(session.name), status: isOffline(session) ? "Not connected" : Self.status(of: session), detail: Self.branch(of: session).map(Self.cut),
            outcome: session.outcome.map(Self.words).map(Self.cut),
            more: others == 0 ? nil : others == 1 ? "1 more session" : "\(others) more sessions", own: own ? true : nil)
    }

    /// What an extension shows while the app is closed.
    public static func closed(_ item: WorkItem) -> IssueSection {
        var section = IssueSection(item, in: nil, among: [])
        section.closed = true
        return section
    }

    /// The JSON the host hands the script.
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The sidebar's words (`StatusGlyphStyle`).
    public static func status(of session: Session) -> String {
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
