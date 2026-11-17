import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Opening a transcript (a session switch builds a fresh table) costs the viewport, not the conversation (#456): rows are
/// measured only around the viewport, and each row's height estimate is computed once, not again per width the table
/// passes through on its way to its frame.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptOpenCostTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static func counters(_ probe: Probe) throws -> TranscriptTableCoordinator.Counters {
        try #require(probe.coordinator).counters
    }

    /// Settled with every layout landed (ADR 0014: rows the layout core leaves are hosted and measured only then), then
    /// measured out to the idle reach (#629): whether an open's own clip-view scroll starts the idle pass is AppKit's
    /// timing, so both opens are taken to the same reach.
    static func opened(_ model: Model) async throws -> TranscriptTableCoordinator.Counters {
        let probe = await Probe(model)
        await probe.settle { probe.coordinator?.layoutStore.isIdle == true && probe.coordinator?.hasPendingLandings == false }
        try #require(probe.coordinator).measureNearViewport(reach: TranscriptTableCoordinator.idleReach)
        await probe.settle()
        return try counters(probe)
    }

    @Test func openingALongTranscriptMeasuresNoMoreRowsThanAShortOne() async throws {
        let short = try await Self.opened(Model(TranscriptOpenBenchmark.rows(turns: 2), hasMore: false))
        let long = try await Self.opened(Model(TranscriptOpenBenchmark.rows(turns: 40), hasMore: true))
        #expect(long.measurements <= short.measurements + 2, "long \(long.measurements), short \(short.measurements)")
        #expect(long.cellsMade <= short.cellsMade + 2, "long \(long.cellsMade), short \(short.cellsMade)")
    }

    @Test func openingEstimatesEachRowOnce() async throws {
        let rows = TranscriptOpenBenchmark.rows(turns: 40)
        let probe = await Probe(Model(rows, hasMore: true))
        let estimates = try Self.counters(probe).estimates
        // Every row plus Load earlier; the bottom spacer is never estimated.
        #expect(estimates <= rows.count + 1, "\(estimates) estimates for \(rows.count) rows")
    }

    @Test func aWidthChangeAboveTheColumnKeepsTheEstimates() async throws {
        let model = Model(TranscriptOpenBenchmark.rows(turns: 40), hasMore: false)
        let probe = await Probe(model)
        let before = try Self.counters(probe).estimates
        model.width = ContentWidth.conversation + 40
        await probe.settle()
        #expect(try Self.counters(probe).estimates == before)
    }

    @Test func aWidthChangeBelowTheColumnEstimatesAgain() async throws {
        // With rows that stay hosted (unrecognized output, #742) far above the pinned viewport (unmeasured there): drawn
        // rows need no estimate at the new width.
        let rows = (0 ..< 5).map { TranscriptRow.notice(id: "hosted-\($0)", .object(["type": .string("mystery")])) }
            + TranscriptOpenBenchmark.rows(turns: 10)
        let model = Model(rows, hasMore: false)
        let probe = await Probe(model)
        let before = try Self.counters(probe).estimates
        model.width = 500
        await probe.settle()
        let after = try Self.counters(probe).estimates
        // Rows measured or laid out (drawn, ADR 0014) at the new width need no estimate; the hosted rest do.
        #expect(after > before, "\(after - before) new estimates for \(rows.count) rows")
        await probe.expectPinnedAndDrawn()
    }
}
