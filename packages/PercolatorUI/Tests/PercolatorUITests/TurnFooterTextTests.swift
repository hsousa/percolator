import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TurnFooterTextTests {
    @Test func theCostIsLeftOutWhenTheProviderReportsNone() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 6200, costUSD: 0.03)
        #expect(TurnFooterText.text(for: result, showsCost: false) == "6.2s")
        #expect(TurnFooterText.text(for: result, showsCost: true) == "6.2s · $0.03")
        #expect(TurnFooterText.text(for: result) == "6.2s · $0.03")
        // No cost and no duration: Done, whichever way.
        let bare = TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: 0.03)
        #expect(TurnFooterText.text(for: bare, showsCost: false) == "Done")
        let free = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1000, costUSD: nil)
        #expect(TurnFooterText.text(for: free, showsCost: true) == "1.0s")
    }

    @Test func successShowsDurationAndCost() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 6200, costUSD: 0.0312)
        #expect(TurnFooterText.text(for: result) == "6.2s · $0.03")
    }

    @Test func interruptsAndErrorsSaySo() {
        let interrupted = TurnResult(isError: true, subtype: "error_during_execution", text: nil, durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: interrupted) == "Interrupted")
        let codexInterrupted = TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: 3777, costUSD: nil)
        #expect(TurnFooterText.text(for: codexInterrupted) == "Interrupted")
        let failed = TurnResult(isError: true, subtype: "error_max_turns", text: "Too many turns", durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: failed) == "Too many turns")
        let blank = TurnResult(isError: true, subtype: "error_max_turns", text: "  ", durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: blank) == "Failed")
    }

    @Test func missingNumbersAreOmitted() {
        #expect(TurnFooterText.text(for: TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)) == "Done")
    }

    @Test func aTurnThatHitALimitSaysSoInsteadOfTheRawError() {
        let limited = TurnResult(isError: true, subtype: "success", text: "Claude AI usage limit reached|1793000000", durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: limited, limit: AgentLimit(kind: .session)) == "Limit reached")
        #expect(TurnFooterText.text(for: limited) == "Claude AI usage limit reached|1793000000")
    }

    // MARK: Which turn is the limit's (TranscriptBuilder)

    static let now = Date(timeIntervalSince1970: 1_792_932_600)
    static func failed(_ text: String) -> ConversationItem {
        .turnResult(TurnResult(isError: true, subtype: "success", text: text, durationMs: nil, costUSD: nil))
    }
    static let items: [ConversationItem] = [
        .user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), failed("Overloaded"),
        .user(UserMessage(id: "u2", text: "two", parentToolUseID: nil)), failed("usage limit reached"),
    ]

    static func footers(_ activity: AgentActivity) -> [String] {
        TranscriptBuilder.rows(from: Conversation(items: items), activity: activity, now: now).compactMap {
            if case let .turn(_, result, limit) = $0 { TurnFooterText.text(for: result, limit: limit) } else { nil }
        }
    }

    @Test func onlyTheLastTurnIsTheLimitsAndOlderErrorsKeepTheirText() {
        let limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(600))
        #expect(Self.footers(AgentActivity(limit: limit)) == ["Overloaded", "Limit reached"])
        #expect(Self.footers(AgentActivity()) == ["Overloaded", "usage limit reached"])
    }

    static func footers(_ items: [ConversationItem], _ activity: AgentActivity) -> [String] {
        TranscriptBuilder.rows(from: Conversation(items: items), activity: activity, now: now).compactMap {
            if case let .turn(_, result, limit) = $0 { TurnFooterText.text(for: result, limit: limit) } else { nil }
        }
    }

    @Test func aSuccessfulLastTurnKeepsItsFooterUnderAnActiveLimit() {
        // Overage: the limit is reported but the turn succeeded.
        let done = ConversationItem.turnResult(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 6200, costUSD: nil))
        let items: [ConversationItem] = [.user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), done]
        #expect(Self.footers(items, AgentActivity(limit: AgentLimit(kind: .session))) == ["6.2s"])
    }

    @Test func aLatestPromptWithNoResultDoesNotRelabelThePreviousTurn() {
        let items: [ConversationItem] = [
            .user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), Self.failed("Overloaded"),
            .user(UserMessage(id: "u2", text: "two", parentToolUseID: nil)),
        ]
        #expect(Self.footers(items, AgentActivity(limit: AgentLimit(kind: .session))) == ["Overloaded"])
    }

    @Test func aLimitPastItsResetOrARunningTurnLabelsNothing() {
        let past = AgentLimit(kind: .session, resetsAt: Self.now)
        #expect(Self.footers(AgentActivity(limit: past)) == ["Overloaded", "usage limit reached"])
        let limit = AgentLimit(kind: .weekly)
        #expect(Self.footers(AgentActivity(isTurnActive: true, limit: limit)) == ["Overloaded", "usage limit reached"])
    }
}
