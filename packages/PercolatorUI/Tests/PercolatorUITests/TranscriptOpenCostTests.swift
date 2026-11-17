import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Opening a transcript (a session switch builds a fresh table) costs the viewport, not the conversation (#456, ADR
/// 0014): cells are made only for the rows around the viewport, each row is asked of the layout store once, and a width
/// change above the conversation column (the same layout context) asks for nothing again.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptOpenCostTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static func counters(_ probe: Probe) throws -> TranscriptTableCoordinator.Counters {
        try #require(probe.coordinator).counters
    }

    /// Settled with every layout landed.
    static func opened(_ model: Model) async throws -> Probe {
        let probe = await Probe(model)
        await probe.settle { probe.coordinator?.layoutStore.isIdle == true && probe.coordinator?.hasPendingLandings == false }
        return probe
    }

    @Test func openingALongTranscriptMakesNoMoreCellsThanAShortOne() async throws {
        let short = try Self.counters(try await Self.opened(Model(TranscriptOpenBenchmark.rows(turns: 2), hasMore: false)))
        let long = try Self.counters(try await Self.opened(Model(TranscriptOpenBenchmark.rows(turns: 40), hasMore: true)))
        #expect(long.drawnCellsMade <= max(short.drawnCellsMade, 1) + 24,
                "long \(long.drawnCellsMade), short \(short.drawnCellsMade)")
    }

    @Test func openingAsksForEachRowsLayoutOnce() async throws {
        let rows = TranscriptOpenBenchmark.rows(turns: 40)
        let probe = try await Self.opened(Model(rows, hasMore: true))
        let requests = try Self.counters(probe).layoutRequests
        #expect(requests == rows.count, "\(requests) layout requests for \(rows.count) rows")
    }

    @Test func aWidthChangeAboveTheColumnAsksForNothing() async throws {
        let model = Model(TranscriptOpenBenchmark.rows(turns: 40), hasMore: false)
        let probe = try await Self.opened(model)
        let before = try Self.counters(probe).layoutRequests
        model.width = ContentWidth.conversation + 40
        await probe.settle()
        #expect(try Self.counters(probe).layoutRequests == before)
    }

    @Test func aWidthChangeBelowTheColumnLaysOutAgain() async throws {
        let rows = TranscriptOpenBenchmark.rows(turns: 10)
        let model = Model(rows, hasMore: false)
        let probe = try await Self.opened(model)
        let before = try Self.counters(probe).layoutRequests
        model.width = 500
        await probe.settle { probe.coordinator?.layoutStore.isIdle == true && probe.coordinator?.hasPendingLandings == false }
        let after = try Self.counters(probe).layoutRequests
        #expect(after - before == rows.count, "\(after - before) new requests for \(rows.count) rows")
        await probe.expectPinnedAndDrawn()
    }
}
