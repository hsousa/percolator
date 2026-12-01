import AppKit
import Foundation
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// What one step of a live resize costs (main thread, the step's layout + draw) over the large table-heavy conversation,
/// narrowing below the conversation column (every step rewraps) and widening back.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter TranscriptResizeBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct TranscriptResizeBenchmark {
    /// One resize step: the width set, then the turn that lays out and draws it. Milliseconds.
    static func step(_ model: TranscriptRenderTests.Model, _ host: NSView, to width: Double) async -> Double {
        let start = ContinuousClock.now
        model.width = width
        await runMainLoop(for: 0)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        CATransaction.flush()
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    @Test func liveResizeSteps() async throws {
        let model = TranscriptRenderTests.Model(TranscriptLargeConversation.rows(), hasMore: true)
        let host = NSHostingView(rootView: TranscriptRenderTests.Harness(model: model))
        let window = TestWindow(width: 764, height: 502)
        defer { window.close() }
        window.contentView = host
        window.show()
        host.layoutSubtreeIfNeeded()
        let coordinator = try #require((TranscriptRenderTests.Probe.find(NSTableView.self, in: host) as? TranscriptTableView)?.coordinator)
        while !coordinator.layoutStore.isIdle || coordinator.hasPendingLandings { await runMainLoop(for: 0.01) }
        coordinator.liveResizeOverride = true
        // Below the conversation column: every step rewraps.
        let widths = Array(stride(from: 680.0, through: 420, by: -4)) + Array(stride(from: 424.0, through: 680, by: 4))
        var steps: [Double] = []
        coordinator.counters = .init()
        for width in widths {
            steps.append(await Self.step(model, host, to: width))
            await Task.yield()  // late layouts land between steps, as between frames
        }
        let sorted = steps.sorted()
        func pct(_ p: Double) -> String { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))].formatted(.number.precision(.fractionLength(1))) }
        let counters = coordinator.counters
        print("TranscriptResizeBenchmark \(steps.count) steps: median \(pct(0.5)) ms, p90 \(pct(0.9)) ms, max \(pct(1)) ms; "
            + "laid out now \(counters.layoutsNow), width-noted rows \(counters.widthNotedRows), landings \(counters.landings), "
            + "cell configures \(counters.cellConfigures)")
    }
}

