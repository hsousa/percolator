import Foundation

/// How a session's agent says its work ended up (`session_report`), separate from `SessionStatus` (the process).
public enum SessionOutcomeState: String, Codable, Hashable, Sendable, CaseIterable {
    case done, blocked, failed
}

/// `Session.outcome` (122, #698, ADR 0012): the agent's own claim, cleared by the daemon when a new turn starts.
public struct SessionOutcome: Codable, Hashable, Sendable {
    /// Longest `summary` the daemon stores, in characters (it trims to one line and cuts here).
    public static let maxSummaryLength = 200

    public var state: SessionOutcomeState
    public var summary: String
    public var at: Date

    public init(state: SessionOutcomeState, summary: String, at: Date) {
        self.state = state
        self.summary = summary
        self.at = at
    }
}

/// `session.report` (122, #698): the session's own agent reports its outcome; answered with `.session`. `summary` is
/// required (the daemon trims it to one line and caps it at `SessionOutcome.maxSummaryLength`).
public struct SessionReportParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var state: SessionOutcomeState
    public var summary: String

    public init(sessionID: SessionID, state: SessionOutcomeState, summary: String) {
        self.sessionID = sessionID
        self.state = state
        self.summary = summary
    }
}
