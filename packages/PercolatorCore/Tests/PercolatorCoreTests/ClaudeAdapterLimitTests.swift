import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Turn results that hit a usage limit carry `hitLimit` (#1079).
@Suite(.timeLimit(.minutes(1))) struct ClaudeAdapterLimitTests {
    private static func turnEnd(_ outputs: [ProviderOutput]) -> TurnResult? {
        outputs.lazy.compactMap { if case let .event(.turnCompleted(result)) = $0 { result } else { nil } }.first
    }

    @Test(arguments: [
        FakeLine.limitResult(text: "Usage limit reached, resets 1792191600", status: nil),
        FakeLine.limitResult(text: "", status: 429),
        FakeLine.limitResult(text: "You've hit your 5-hour limit · resets 12am (Europe/Lisbon)", status: nil),
    ])
    func aLimitResultSaysItHitTheLimit(_ line: String) {
        var adapter = ClaudeAdapter()
        #expect(Self.turnEnd(adapter.decode(Data(line.utf8)))?.hitLimit == true)
    }

    @Test func anOrdinaryOrSuccessfulResultDoesNot() {
        var adapter = ClaudeAdapter()
        #expect(Self.turnEnd(adapter.decode(Data(FakeLine.errorResult("Tool failed").utf8)))?.hitLimit == nil)
        #expect(Self.turnEnd(adapter.decode(Data(FakeLine.result("You've hit your limit").utf8)))?.hitLimit == nil)
    }

    /// Claude refuses with a `rate_limit_event` and then ends the turn with text the detector may not know: the
    /// turn still hit the limit, and only that turn.
    @Test func aRefusingRateLimitEventMarksTheTurnsErrorResultOnly() {
        var adapter = ClaudeAdapter()
        _ = adapter.decode(Data(FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: 1_792_191_600).utf8))
        let limited = Self.turnEnd(adapter.decode(Data(FakeLine.errorResult("Some new wording").utf8)))
        #expect(limited?.hitLimit == true)
        #expect(Self.turnEnd(adapter.decode(Data(FakeLine.errorResult("Tool failed").utf8)))?.hitLimit == nil)
        // Overage: refused, yet the turn succeeded.
        _ = adapter.decode(Data(FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: 1_792_191_600).utf8))
        #expect(Self.turnEnd(adapter.decode(Data(FakeLine.result("Done").utf8)))?.hitLimit == nil)
        #expect(Self.turnEnd(adapter.decode(Data(FakeLine.errorResult("Tool failed").utf8)))?.hitLimit == nil)
    }
}
