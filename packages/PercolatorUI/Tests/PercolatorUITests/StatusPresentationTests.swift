import Testing
import PercolatorClient
@testable import PercolatorUI

@Suite struct StatusPresentationTests {
    @Test func idleHasNoBadge() {
        #expect(StatusPresentation(.none) == nil)
    }

    @Test func everyBadgeHasASymbolOrASpinnerAndAFixedTone() throws {
        let running = try #require(StatusPresentation(.running))
        #expect(running.symbol == nil)
        #expect(running.tone == .tint)
        let waiting = try #require(StatusPresentation(.waiting))
        #expect(waiting.symbol == "exclamationmark.circle.fill")
        #expect(waiting.tone == .waiting)
        let stopped = try #require(StatusPresentation(.stopped))
        #expect(stopped.symbol == "exclamationmark.triangle.fill")
        #expect(stopped.tone == .error)
        let missing = try #require(StatusPresentation(.missing))
        #expect(missing.symbol == "questionmark.folder")
        #expect(missing.tone == .secondary)
    }

    @Test func unreadIsAQuietTintDot() throws {
        let unread = try #require(StatusPresentation(.unread))
        #expect(unread.symbol == "circle.fill")
        #expect(unread.tone == .tint)
    }

    @Test func limitedIsAClockInTheWarningTone() throws {
        let limited = try #require(StatusPresentation(.limited))
        #expect(limited.symbol == "clock.fill")
        #expect(limited.tone == .waiting)
        #expect(String(localized: limited.label) == "Limit reached")
    }
}
