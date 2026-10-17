import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct TurnFooterTextTests {
    @Test func successShowsDurationAndCost() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 6200, costUSD: 0.0312)
        #expect(TurnFooterText.text(for: result) == "6.2s · $0.03")
    }

    @Test func interruptsAndErrorsSaySo() {
        let interrupted = TurnResult(isError: true, subtype: "error_during_execution", text: nil, durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: interrupted) == "Interrupted")
        let failed = TurnResult(isError: true, subtype: "error_max_turns", text: "Too many turns", durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: failed) == "Too many turns")
        let blank = TurnResult(isError: true, subtype: "error_max_turns", text: "  ", durationMs: nil, costUSD: nil)
        #expect(TurnFooterText.text(for: blank) == "Failed")
    }

    @Test func missingNumbersAreOmitted() {
        #expect(TurnFooterText.text(for: TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)) == "Done")
    }
}
