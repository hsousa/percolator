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
    static func opened(_ model: Model, scrollers: NSScroller.Style = .overlay) async throws -> Probe {
        let probe = await Probe(model, scrollers: scrollers)
        await probe.settle { probe.coordinator?.layoutStore.isIdle == true && probe.coordinator?.hasPendingLandings == false }
        return probe
    }

    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func openingALongTranscriptMakesNoMoreCellsThanAShortOne(scrollers: NSScroller.Style) async throws {
        let short = try Self.counters(try await Self.opened(Model(TranscriptOpenBenchmark.rows(turns: 2), hasMore: false), scrollers: scrollers))
        let long = try Self.counters(try await Self.opened(Model(TranscriptOpenBenchmark.rows(turns: 40), hasMore: true), scrollers: scrollers))
        #expect(long.drawnCellsMade <= max(short.drawnCellsMade, 1) + 24,
                "long \(long.drawnCellsMade), short \(short.drawnCellsMade)")
    }

    /// Legacy (always-visible) scrollers too (#1148): the scroller showing after the first layout narrows the clip, never
    /// the column rows lay out at.
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func openingAsksForEachRowsLayoutOnce(scrollers: NSScroller.Style) async throws {
        let rows = TranscriptOpenBenchmark.rows(turns: 40)
        let probe = try await Self.opened(Model(rows, hasMore: true), scrollers: scrollers)
        let requests = try Self.counters(probe).layoutRequests
        #expect(requests == rows.count, "\(requests) layout requests for \(rows.count) rows")
        await probe.expectPinnedAndDrawn()
    }

    /// With legacy scrollers rows lay out at the width the clip has with the scroller shown, so a short transcript
    /// growing past the viewport (its scroller appearing) asks nothing again for the rows it had (#1148).
    @Test func aLegacyScrollerAppearingAsksForNothingAgain() async throws {
        let overlay = try await Self.requestsGrowingPastTheViewport(scrollers: .overlay)
        let legacy = try await Self.requestsGrowingPastTheViewport(scrollers: .legacy)
        #expect(legacy == overlay, "legacy \(legacy), overlay \(overlay) requests for the rows added")
    }

    /// The layout requests a short transcript growing past the viewport makes.
    static func requestsGrowingPastTheViewport(scrollers: NSScroller.Style) async throws -> Int {
        let long = TranscriptOpenBenchmark.rows(turns: 40)
        let model = Model(Array(long.prefix(1)), hasMore: false)
        let probe = try await Self.opened(model, scrollers: scrollers)
        let scrollView = try #require(probe.scrollView)
        if scrollers == .legacy { #expect(scrollView.verticalScroller?.isHidden != false, "a scroller at open") }
        let scroller = scrollers == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let coordinator = try #require(probe.coordinator)
        #expect(coordinator.layoutContext.width == TranscriptColumn.contentWidth(forColumn: Double(scrollView.frame.width - scroller)))
        let before = try Self.counters(probe).layoutRequests
        model.replace(long, hasMore: false)
        await probe.settle { probe.coordinator?.layoutStore.isIdle == true && probe.coordinator?.hasPendingLandings == false }
        if scrollers == .legacy { #expect(try #require(scrollView.verticalScroller).isHidden == false) }
        await probe.expectPinnedAndDrawn()
        return try Self.counters(probe).layoutRequests - before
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
