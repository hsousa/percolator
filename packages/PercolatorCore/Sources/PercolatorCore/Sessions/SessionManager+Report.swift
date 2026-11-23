import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `session.report` (#698, ADR 0012): stores the session's own agent's outcome (done/blocked/failed) with its summary
    /// cut to one line of at most `SessionOutcome.maxSummaryLength` characters, published as one `session.upserted`. The
    /// agent's claim only: it never changes `SessionStatus`. The next turn start clears it (`AgentSupervisor`). Refused for
    /// an unknown (`notFound`) or archived session and for an empty summary (`invalidRequest`).
    public func reportSession(_ params: SessionReportParams) async throws -> Session {
        let summary = Self.reportSummary(params.summary)
        guard !summary.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "A report needs a summary") }
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "The session is archived") }
        let outcome = SessionOutcome(state: params.state, summary: summary, at: now())
        let stored = try await store.updateSession(params.sessionID) { session in
            guard session.status != .archived else { return }
            session.outcome = outcome
        }
        await noteChildReported(stored)
        return stored
    }

    /// Whitespace runs (newlines included) become one space; trimmed, cut at `SessionOutcome.maxSummaryLength`.
    static func reportSummary(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(line.prefix(SessionOutcome.maxSummaryLength))
    }
}
