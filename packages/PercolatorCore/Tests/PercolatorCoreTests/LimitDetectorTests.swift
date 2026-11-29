import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LimitDetectorTests {
    private func info(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    @Test func aRejectedFiveHourWindowIsASessionLimitWithItsReset() throws {
        let limit = LimitDetector.limit(fromInfo: try info(
            #"{"status":"rejected","resetsAt":1792191600,"rateLimitType":"five_hour","overageStatus":"rejected","isUsingOverage":false}"#
        ))
        #expect(limit == AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), overageAvailable: false))
    }

    @Test(arguments: ["seven_day", "seven_day_opus", "seven_day_sonnet"])
    func sevenDayWindowsAreWeekly(_ type: String) throws {
        let limit = LimitDetector.limit(fromInfo: try info(#"{"status":"rejected","rateLimitType":"\#(type)"}"#))
        #expect(limit?.kind == .weekly)
        #expect(limit?.resetsAt == nil)
        #expect(limit?.overageAvailable == nil)
    }

    @Test(arguments: [#""rateLimitType":"monthly_tokens","#, #""rateLimitType":42,"#, ""])
    func anUnknownOrMissingTypeIsOther(_ type: String) throws {
        #expect(LimitDetector.limit(fromInfo: try info(#"{\#(type)"status":"rejected"}"#))?.kind == .other)
    }

    @Test(arguments: [
        #"{"status":"allowed","resetsAt":1792191600,"rateLimitType":"five_hour"}"#,
        #"{"status":"allowed_warning","resetsAt":1792191600,"rateLimitType":"five_hour"}"#,
        #"{"resetsAt":1792191600,"rateLimitType":"five_hour"}"#,
        #"{"status":7,"rateLimitType":"five_hour"}"#,
        #"{"status":"","rateLimitType":"five_hour"}"#,
        #""rejected""#,
        #"null"#,
        #"[{"status":"rejected"}]"#,
    ])
    func allowedMissingOrGarbageInfoIsNoLimit(_ json: String) throws {
        #expect(LimitDetector.limit(fromInfo: try info(json)) == nil)
    }

    @Test(arguments: [#""soon""#, "-5", "0", "1e300", "true"])
    func aGarbageResetIsDropped(_ resetsAt: String) throws {
        let limit = LimitDetector.limit(fromInfo: try info(#"{"status":"rejected","rateLimitType":"five_hour","resetsAt":\#(resetsAt)}"#))
        #expect(limit == AgentLimit(kind: .session))
    }

    @Test func overageIsAvailableWhenInUseOrAllowed() throws {
        let using = LimitDetector.limit(fromInfo: try info(#"{"status":"rejected","isUsingOverage":true,"overageStatus":"rejected"}"#))
        #expect(using?.overageAvailable == true)
        let allowed = LimitDetector.limit(fromInfo: try info(#"{"status":"rejected","isUsingOverage":false,"overageStatus":"allowed"}"#))
        #expect(allowed?.overageAvailable == true)
        let rejected = LimitDetector.limit(fromInfo: try info(#"{"status":"rejected","overageStatus":"rejected"}"#))
        #expect(rejected?.overageAvailable == false)
    }

    @Test(arguments: [nil, "", "Tool failed", String(repeating: "x", count: 5000)])
    func a429IsALimitWhateverItsText(_ text: String?) {
        #expect(LimitDetector.limit(fromResultText: text, apiErrorStatus: 429) == AgentLimit(kind: .other))
    }

    @Test(arguments: [
        "You've hit your limit · resets 3pm (Europe/Lisbon)",
        "Claude AI usage limit reached",
        "5-hour limit reached ∙ resets 5pm",
        "5-hour limit reached ∙ resets 3pm",
        "Session limit reached",
        "Weekly limit reached",
        "You've hit your limit",
        "  YOU'VE HIT YOUR LIMIT  ",
        "You've hit your 5-hour limit · resets 12am (Europe/Lisbon)",
        "You’ve hit your weekly limit",
        "You've hit your session limit",
    ])
    func limitTextIsALimit(_ text: String) {
        #expect(LimitDetector.limit(fromResultText: text, apiErrorStatus: nil) == AgentLimit(kind: .other))
    }

    @Test(arguments: [
        "Tool failed", "", "API Error: 500 Internal server error", "OAuth token has expired. Please run /login",
        "The rate of change is limited", "\u{202E}timil ruoy tih\u{0007}",
        // "limit reached" with a qualifier that isn't a usage limit.
        "Context limit reached", "Max turns limit reached", "Error: context limit reached, compact the conversation",
        "Output token limit reached", "limit reached",
        // "hit your … limit" only with a usage qualifier.
        "You've hit your context limit", "You've hit your token limit",
    ])
    func ordinaryErrorsAreNoLimit(_ text: String) {
        #expect(LimitDetector.limit(fromResultText: text, apiErrorStatus: nil) == nil)
        #expect(LimitDetector.limit(fromResultText: text, apiErrorStatus: 500) == nil)
    }

    @Test func noTextAndNoStatusIsNoLimit() {
        #expect(LimitDetector.limit(fromResultText: nil, apiErrorStatus: nil) == nil)
    }

    @Test func longTextIsProseNotALimit() {
        let prose = "The usage limit reached its peak. " + String(repeating: "More explanation. ", count: 40)
        #expect(prose.count > LimitDetector.maxTextLength)
        #expect(LimitDetector.limit(fromResultText: prose, apiErrorStatus: nil) == nil)
        let exact = "usage limit" + String(repeating: "y", count: LimitDetector.maxTextLength - 11)
        #expect(exact.count == LimitDetector.maxTextLength)
        #expect(LimitDetector.limit(fromResultText: exact, apiErrorStatus: nil) != nil)
    }

    @Test(arguments: [
        ("Usage limit reached, resets 2026-10-25T18:00:00Z.", Date(timeIntervalSince1970: 1_792_951_200)),
        ("Usage limit reached · resets 2026-10-25T18:00:00.000Z", Date(timeIntervalSince1970: 1_792_951_200)),
        ("You've hit your limit, resets 1792191600", Date(timeIntervalSince1970: 1_792_191_600)),
        ("Claude AI usage limit reached|1792191600", Date(timeIntervalSince1970: 1_792_191_600)),
    ])
    func aParseableResetIsKept(_ text: String, _ reset: Date) {
        #expect(LimitDetector.limit(fromResultText: text, apiErrorStatus: nil)?.resetsAt == reset)
        #expect(LimitDetector.limit(fromResultText: text, apiErrorStatus: 429)?.resetsAt == reset)
    }

    @Test(arguments: [
        "You've hit your limit · resets 3pm (Europe/Lisbon)", "Usage limit reached, resets soon", "Usage limit reached, resets",
        "Usage limit reached, resets -12", "Usage limit reached, resets 99999999999999999999999",
        "Claude AI usage limit reached|tomorrow",
    ])
    func anUnparseableResetIsNil(_ text: String) {
        let limit = LimitDetector.limit(fromResultText: text, apiErrorStatus: nil)
        #expect(limit != nil)
        #expect(limit?.resetsAt == nil)
    }
}
