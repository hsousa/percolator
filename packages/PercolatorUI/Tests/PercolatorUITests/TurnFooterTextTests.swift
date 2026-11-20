import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TurnFooterTextTests {
    static let en = Locale(identifier: "en_GB")
    static let utc = TimeZone(identifier: "UTC")!
    /// 2026-10-26 09:47:00 UTC.
    static let at = Date(timeIntervalSince1970: 1_793_008_020)
    static func ok(_ seconds: Double, cost: Double? = nil) -> TurnResult {
        TurnResult(isError: false, subtype: "success", text: nil, durationMs: Int((seconds * 1000).rounded()), costUSD: cost)
    }
    static func text(_ result: TurnResult, showsCost: Bool = true, at: Date? = Self.at, now: Date = Self.at) -> String {
        TurnFooterText.text(for: result, showsCost: showsCost, at: at, now: now, locale: en, timeZone: utc)
    }

    @Test func aSuccessfulTurnShowsAFooterOnlyFromThirtySeconds() {
        #expect(!TurnFooterText.isShown(Self.ok(29.9), limit: nil))
        #expect(TurnFooterText.isShown(Self.ok(30), limit: nil))
        #expect(!TurnFooterText.isShown(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: 1), limit: nil))
    }

    @Test func failuresInterruptsAndLimitsAlwaysShow() {
        let failed = TurnResult(isError: true, subtype: "error_max_turns", text: "Too many", durationMs: 100, costUSD: nil)
        #expect(TurnFooterText.isShown(failed, limit: nil))
        let interrupted = TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: 100, costUSD: nil)
        #expect(TurnFooterText.isShown(interrupted, limit: nil))
        #expect(TurnFooterText.isShown(Self.ok(1), limit: AgentLimit(kind: .session)))
    }

    @Test func workedForFormatsMinutesAndHours() {
        #expect(Self.text(Self.ok(30), at: nil) == "Worked for 30s")
        #expect(Self.text(Self.ok(252), at: nil) == "Worked for 4m 12s")
        #expect(Self.text(Self.ok(60), at: nil) == "Worked for 1m 0s")
        #expect(Self.text(Self.ok(3720), at: nil) == "Worked for 1h 2m")
    }

    @Test func theClockTimeFollowsAndTheDateComesWhenNotToday() {
        #expect(Self.text(Self.ok(252)) == "Worked for 4m 12s · 09:47")
        let yesterday = Self.at.addingTimeInterval(-86_400)
        let other = Self.text(Self.ok(252), at: yesterday)
        #expect(other.hasPrefix("Worked for 4m 12s · "))
        #expect(other.contains("25"))
        #expect(other.hasSuffix("09:47"))
    }

    @Test func theCostIsLeftOutWhenTheProviderReportsNone() {
        let result = Self.ok(252, cost: 0.03)
        #expect(Self.text(result, showsCost: false) == "Worked for 4m 12s · 09:47")
        #expect(Self.text(result, showsCost: true) == "Worked for 4m 12s · 09:47 · $0.03")
        #expect(Self.text(result, at: nil) == "Worked for 4m 12s · $0.03")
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
            if case let .turn(_, result, limit, at) = $0 { TurnFooterText.text(for: result, limit: limit, at: at) } else { nil }
        }
    }

    @Test func onlyTheLastTurnIsTheLimitsAndOlderErrorsKeepTheirText() {
        let limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(600))
        #expect(Self.footers(AgentActivity(limit: limit)) == ["Overloaded", "Limit reached"])
        #expect(Self.footers(AgentActivity()) == ["Overloaded", "usage limit reached"])
    }

    static func footers(_ items: [ConversationItem], _ activity: AgentActivity) -> [String] {
        TranscriptBuilder.rows(from: Conversation(items: items), activity: activity, now: now).compactMap {
            if case let .turn(_, result, limit, at) = $0 { TurnFooterText.text(for: result, limit: limit, at: at) } else { nil }
        }
    }

    @Test func aSuccessfulLastTurnKeepsItsFooterUnderAnActiveLimit() {
        // Overage: the limit is reported but the turn succeeded.
        let done = ConversationItem.turnResult(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 90_000, costUSD: nil))
        let items: [ConversationItem] = [.user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), done]
        #expect(Self.footers(items, AgentActivity(limit: AgentLimit(kind: .session))) == ["Worked for 1m 30s"])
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

    @Test func aShortSuccessfulTurnGetsNoFooterRowAndALongOneCarriesItsReplyTime() {
        let reply = AssistantMessage(id: "a1", parentToolUseID: nil, blocks: [.text("hi")], sentAt: Self.at)
        func turns(_ seconds: Double) -> [TranscriptRow] {
            let items: [ConversationItem] = [.user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), .assistant(reply),
                                             .turnResult(Self.ok(seconds))]
            return TranscriptBuilder.rows(from: Conversation(items: items), activity: AgentActivity(), now: Self.now).filter {
                if case .turn = $0 { true } else { false }
            }
        }
        #expect(turns(29.9).isEmpty)
        guard case let .turn(_, _, _, at)? = turns(30).first else { Issue.record("no footer row"); return }
        #expect(at == Self.at)
    }
}
