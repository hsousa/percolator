import Foundation

/// How a session's agent says its work ended up (`session_report`), separate from `SessionStatus` (the process).
public enum SessionOutcomeState: String, Codable, Hashable, Sendable, CaseIterable {
    case done, blocked, failed
    /// Added in 159 (#1120): the agent's part is finished and the person acts next (the summary names that step).
    case handoff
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
/// required (the daemon trims it to one line and caps it at `SessionOutcome.maxSummaryLength`). `confirm` (159, #1120):
/// a `done` the daemon found work left in the checkout for (uncommitted changes, unlanded commits) is refused
/// `reportUnconfirmed` and stored only when sent again with `confirm: true`. Omitted unless true; malformed reads nil.
public struct SessionReportParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var state: SessionOutcomeState
    public var summary: String
    public var confirm: Bool?

    public init(sessionID: SessionID, state: SessionOutcomeState, summary: String, confirm: Bool? = nil) {
        self.sessionID = sessionID
        self.state = state
        self.summary = summary
        self.confirm = confirm == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case sessionID, state, summary, confirm }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        state = try container.decode(SessionOutcomeState.self, forKey: .state)
        summary = try container.decode(String.self, forKey: .summary)
        confirm = (try? container.decodeIfPresent(Bool.self, forKey: .confirm)) == true ? true : nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(state, forKey: .state)
        try container.encode(summary, forKey: .summary)
        if confirm == true { try container.encode(true, forKey: .confirm) }
    }
}
