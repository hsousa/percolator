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
        #expect(!TurnFooterText.isShown(Self.ok(29.9)))
        #expect(TurnFooterText.isShown(Self.ok(30)))
        #expect(!TurnFooterText.isShown(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: 1)))
    }

    @Test func failuresInterruptsAndPastLimitsAlwaysShow() {
        let failed = TurnResult(isError: true, subtype: "error_max_turns", text: "Too many", durationMs: 100, costUSD: nil)
        #expect(TurnFooterText.isShown(failed))
        let interrupted = TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: 100, costUSD: nil)
        #expect(TurnFooterText.isShown(interrupted))
        #expect(TurnFooterText.isShown(Self.limited("x", durationMs: 1)))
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

    /// Claude can flag a finished turn `is_error` with the agent's whole reply as `result`: not a failure reason.
    @Test func aLongOrMultilineResultIsNotShownAsTheFailure() {
        let reply = "## Done\n\nThe transcript and the diff tab now share one place."
        let multiline = TurnResult(isError: true, subtype: "success", text: reply, durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: multiline) == "Failed")
        let long = TurnResult(isError: true, subtype: "success", text: String(repeating: "a", count: 201), durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: long) == "Failed")
    }

    /// #1079: a turn that hit a limit since cleared is a neutral past-tense note, never the error tone or its raw text.
    @Test func aTurnThatHitAClearedLimitSaysLimitReset() {
        let limited = Self.limited("Claude AI usage limit reached|1793000000")
        #expect(TurnFooterText.text(for: limited) == "Limit reset")
        #expect(!TurnFooterText.isErrorTone(limited))
        let older = TurnResult(isError: true, subtype: "success", text: "Claude AI usage limit reached|1793000000", durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: older) == "Claude AI usage limit reached|1793000000")
        #expect(TurnFooterText.isErrorTone(older))
        #expect(!TurnFooterText.isErrorTone(Self.ok(30)))
    }

    // MARK: Which turn is the limit's (TranscriptBuilder)

    static let now = Date(timeIntervalSince1970: 1_792_932_600)
    static func failed(_ text: String) -> ConversationItem {
        .turnResult(TurnResult(isError: true, subtype: "success", text: text, durationMs: nil, costUSD: nil))
    }
    static func limited(_ text: String, durationMs: Int? = nil) -> TurnResult {
        TurnResult(isError: true, subtype: "success", text: text, durationMs: durationMs, costUSD: nil, hitLimit: true)
    }
    static let items: [ConversationItem] = [
        .user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), failed("Overloaded"),
        .user(UserMessage(id: "u2", text: "two", parentToolUseID: nil)), failed("usage limit reached"),
    ]

    static func footers(_ activity: AgentActivity) -> [String] {
        TranscriptBuilder.rows(from: Conversation(items: items), activity: activity, now: now).compactMap {
            if case let .turn(_, result, at) = $0 { TurnFooterText.text(for: result, at: at) } else { nil }
        }
    }

    /// #1079: while the banner is up the limited turn has no footer (the banner says it); older errors keep theirs.
    @Test func theLimitedTurnHasNoFooterWhileTheBannerIsUp() {
        let limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(600))
        #expect(LimitBannerModel.bannerLimit(for: AgentActivity(limit: limit)) == limit)
        #expect(Self.footers(AgentActivity(limit: limit)) == ["Overloaded"])
        #expect(Self.footers(AgentActivity()) == ["Overloaded", "usage limit reached"])
    }

    @Test func aTurnThatHitALimitReadsLimitResetOnceItClears() {
        let items: [ConversationItem] = [.user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), .turnResult(Self.limited("x"))]
        let limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(600))
        #expect(Self.footers(items, AgentActivity(limit: limit)) == [])
        #expect(Self.footers(items, AgentActivity()) == ["Limit reset"])
        // Past its reset, not cleared by the daemon yet: the banner is gone, so is the wait.
        #expect(Self.footers(items, AgentActivity(limit: AgentLimit(kind: .session, resetsAt: Self.now))) == ["Limit reset"])
    }

    /// #1398: a woken turn (a background task finished) that ran into the same limit adds no second "Limit reset".
    @Test func aRunOfLimitedTurnsShowsOneLimitReset() {
        let notice = ConversationItem.notice(AgentNotice(level: .info, text: "Background command finished"))
        let items: [ConversationItem] = [
            .user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), .turnResult(Self.limited("x")),
            notice, .turnResult(Self.limited("x")), notice, .turnResult(Self.limited("x")),
        ]
        #expect(Self.footers(items, AgentActivity()) == ["Limit reset"])
        let limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(600))
        #expect(Self.footers(items, AgentActivity(limit: limit)) == [])
        // A prompt between two limits: each is its own wait.
        let prompted = items + [.user(UserMessage(id: "u2", text: "two", parentToolUseID: nil)), .turnResult(Self.limited("x"))]
        #expect(Self.footers(prompted, AgentActivity()) == ["Limit reset", "Limit reset"])
        #expect(Self.footers(prompted, AgentActivity(limit: limit)) == ["Limit reset"])
        // A turn that ended otherwise between them breaks the run.
        let broken = items + [Self.failed("Overloaded"), .turnResult(Self.limited("x"))]
        #expect(Self.footers(broken, AgentActivity()) == ["Limit reset", "Overloaded", "Limit reset"])
        // Another limit (its text names another reset) is its own wait, as is one after the process exited.
        let another = items + [notice, .turnResult(Self.limited("resets 6pm"))]
        #expect(Self.footers(another, AgentActivity()) == ["Limit reset", "Limit reset"])
        #expect(Self.footers(another, AgentActivity(limit: limit)) == ["Limit reset"])
        let exited = items + [.processExit(ProcessExit(status: 1, signaled: false, message: nil)), .turnResult(Self.limited("x"))]
        #expect(Self.footers(exited, AgentActivity()) == ["Limit reset", "Limit reset"])
    }

    // MARK: The provider's own limit reply (#1079)

    static func reply(_ text: String, id: String = "a1") -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: nil, blocks: [.text(text)], sentAt: nil))
    }
    static func texts(_ items: [ConversationItem], _ activity: AgentActivity = AgentActivity()) -> [String] {
        TranscriptBuilder.rows(from: Conversation(items: items), activity: activity, now: now).compactMap {
            if case let .text(_, text, _, _, _) = $0 { text } else { nil }
        }
    }

    @Test func theReplyRepeatingTheLimitIsHiddenWhetherOrNotTheLimitStillHolds() {
        let items: [ConversationItem] = [
            .user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), Self.reply("Working on it", id: "a0"),
            // Claude's reply uses a curly apostrophe, its result a straight one.
            Self.reply("You’ve hit your 5-hour limit · resets 12am (Europe/Lisbon)\n"),
            .turnResult(Self.limited("You've hit your 5-hour limit · resets 12am (Europe/Lisbon)")),
        ]
        #expect(Self.texts(items) == ["Working on it"])
        #expect(Self.texts(items, AgentActivity(limit: AgentLimit(kind: .session))) == ["Working on it"])
    }

    @Test func aReplyIsKeptUnlessItRepeatsTheLimitOfTheTurnItEnds() {
        let user = ConversationItem.user(UserMessage(id: "u1", text: "one", parentToolUseID: nil))
        // Different text.
        #expect(Self.texts([user, Self.reply("Something else"), .turnResult(Self.limited("You've hit your limit"))]) == ["Something else"])
        // Same text, but the turn succeeded.
        let succeeded = TurnResult(isError: false, subtype: "success", text: "Done", durationMs: nil, costUSD: nil)
        #expect(Self.texts([user, Self.reply("Done"), .turnResult(succeeded)]) == ["Done"])
        // An interrupted turn's footer says "Interrupted", not the text.
        let interrupted = TurnResult(isError: true, subtype: "error_during_execution", text: "Half", durationMs: nil, costUSD: nil)
        #expect(Self.texts([user, Self.reply("Half"), .turnResult(interrupted)]) == ["Half"])
        // Not the turn's last item.
        let notLast: [ConversationItem] = [user, Self.reply("Limit"), .notice(AgentNotice(level: .info, text: "n")), .turnResult(Self.limited("Limit"))]
        #expect(Self.texts(notLast) == ["Limit"])
        // A reply with more than the limit text keeps its other blocks.
        let mixed = ConversationItem.assistant(AssistantMessage(id: "a1", parentToolUseID: nil, blocks: [.text("Before"), .text("Limit")], sentAt: nil))
        #expect(Self.texts([user, mixed, .turnResult(Self.limited("Limit"))]) == ["Before"])
        // No text to compare: nothing is hidden.
        #expect(Self.texts([user, Self.reply(""), .turnResult(Self.limited(""))]) == [""])
    }

    @Test func theReplyRepeatingAFailureIsHiddenAndTheFooterSaysIt() {
        let error = "Failed to authenticate: this login reached its time limit"
        let items: [ConversationItem] = [
            .user(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), Self.reply(error), Self.failed(error),
        ]
        #expect(Self.texts(items) == [])
        #expect(Self.footers(items, AgentActivity()) == [error])
    }

    static func footers(_ items: [ConversationItem], _ activity: AgentActivity) -> [String] {
        TranscriptBuilder.rows(from: Conversation(items: items), activity: activity, now: now).compactMap {
            if case let .turn(_, result, at) = $0 { TurnFooterText.text(for: result, at: at) } else { nil }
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
        guard case let .turn(_, _, at)? = turns(30).first else { Issue.record("no footer row"); return }
        #expect(at == Self.at)
    }
}
