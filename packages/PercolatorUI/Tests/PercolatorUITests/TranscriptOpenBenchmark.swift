import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PercolatorUI

/// Time to open a transcript: from hosting `TranscriptView` in an on-screen window to its first settled draw (the
/// scroll position and content height held still), for the app-shaped conversation and the long table-heavy one.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter TranscriptOpenBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct TranscriptOpenBenchmark {
    /// Seconds until the first pass of a run of `stablePasses` passes with the same geometry.
    func secondsToSettle(_ rows: [TranscriptRow], hasMore: Bool) -> Double {
        let start = ContinuousClock.now
        let host = NSHostingView(rootView: TranscriptView(rows: rows, isTurnActive: false, retry: {}, hasMore: hasMore, loadOlder: { false })
            .frame(width: 764, height: 502))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 764, height: 502), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        let stablePasses = 3
        var last: [CGFloat] = []
        var stable = 0
        var settledAt = ContinuousClock.now
        for _ in 0 ..< 400 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            // The end of the pass: everything up to this frame's draw counts.
            let now = ContinuousClock.now
            let scrollView = TranscriptRenderTests.Probe.find(NSScrollView.self, in: host)
            let visible = scrollView?.documentVisibleRect ?? .zero
            let geometry = [visible.minY, visible.height, scrollView?.documentView?.frame.height ?? 0]
            if geometry == last {
                stable += 1
            } else {
                stable = 0
                settledAt = now
            }
            last = geometry
            if stable >= stablePasses { break }
        }
        return (settledAt - start) / .seconds(1)
    }

    @Test func openingLargeConversations() {
        _ = secondsToSettle(TranscriptRenderTests.appShapedRows(), hasMore: true)  // warm up
        let appShaped = secondsToSettle(TranscriptRenderTests.appShapedRows(), hasMore: true)
        let long = secondsToSettle(TranscriptRenderTests.longRows(), hasMore: true)
        print("TranscriptOpenBenchmark: app-shaped 167 rows \(appShaped.formatted(.number.precision(.fractionLength(3)))) s, "
            + "240 rows with 24 tables \(long.formatted(.number.precision(.fractionLength(3)))) s")
    }
}
