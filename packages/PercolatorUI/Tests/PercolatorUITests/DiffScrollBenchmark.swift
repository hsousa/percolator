#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Scroll cost of the Diff tab over a large change (86 Swift files, ~2 900 changed lines): hosts `DiffSurfaceView` in an
/// off-screen window and scrolls it frame by frame while cards load and highlight. Reports the frame times, the worst
/// frames and how many miss a 60 Hz frame.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter DiffScrollBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(10)))
struct DiffScrollBenchmark {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    /// Changed lines per file: mostly small, a few large (as a real branch).
    nonisolated static let sizes: [Int] = (0 ..< 86).map { index in
        switch index % 10 {
        case 0: 160
        case 1, 2: 70
        default: 12
        }
    }

    final class Connection: DiffConnection, @unchecked Sendable {
        let files: [DiffFileSummary]
        init(_ files: [DiffFileSummary]) { self.files = files }
        func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
            (DiffSummary(sessionID: diff, revision: 1, base: "HEAD", files: files, truncated: false), AsyncStream { _ in })
        }
        func diffFile(session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
            let index = files.firstIndex { $0.path == path } ?? 0
            return DiffScrollBenchmark.file(session: session, path: path, hash: files[index].hash, changed: DiffScrollBenchmark.sizes[index])
        }
        func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
            throw ProtocolError(code: .notFound, message: "No such side")
        }
        func unsubscribe(diff: SessionID, scope: DiffScope) async throws {}
        func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary {
            throw ProtocolError(code: .notFound, message: "No commit")
        }
    }

    /// Hunks of `changed` lines (removed/added pairs between context), 3 context lines around each run of 8.
    nonisolated static func file(session: SessionID, path: String, hash: String, changed: Int) -> DiffFile {
        var hunks: [DiffHunk] = []
        var old = 10, new = 10, left = changed
        while left > 0 {
            var lines: [DiffHunkLine] = []
            for offset in 0 ..< 3 {
                lines.append(DiffHunkLine(kind: .context, oldNumber: old, newNumber: new, text: "        let value\(offset) = model.items[\(offset)].name // context"))
                old += 1; new += 1
            }
            let run = min(left, 8)
            for offset in 0 ..< run / 2 {
                lines.append(DiffHunkLine(kind: .removed, oldNumber: old, newNumber: nil, text: "        guard let item = store.item(for: id\(offset)) else { return nil }"))
                old += 1
            }
            for offset in 0 ..< run - run / 2 {
                lines.append(DiffHunkLine(kind: .added, oldNumber: nil, newNumber: new, text: "        guard let item = await store.item(for: id\(offset), in: scope) else { return .none }"))
                new += 1
            }
            for offset in 0 ..< 3 {
                lines.append(DiffHunkLine(kind: .context, oldNumber: old, newNumber: new, text: "    }\(offset == 2 ? "" : " // end \(offset)")"))
                old += 1; new += 1
            }
            hunks.append(DiffHunk(header: "@@ -\(old - 6),6 +\(new - 6),6 @@ func update()", oldStart: old, oldCount: 6, newStart: new, newCount: 6, lines: lines))
            left -= run
            old += 20; new += 20
        }
        return DiffFile(sessionID: session, path: path, hash: hash, isBinary: false, tooLarge: false, hunks: hunks)
    }

    struct Frames {
        var times: [Double] = []
        var summary: String {
            let sorted = times.sorted()
            let total = times.reduce(0, +)
            func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
            let worst = sorted.suffix(5).reversed().map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: ", ")
            return "frames \(times.count), total \(Int(total)) ms, mean \((total / Double(times.count)).formatted(.number.precision(.fractionLength(2)))) ms, "
                + "p50 \(pct(0.5).formatted(.number.precision(.fractionLength(2)))), p95 \(pct(0.95).formatted(.number.precision(.fractionLength(2)))), "
                + ">16.7 ms: \(times.filter { $0 > 16.7 }.count), worst [\(worst)]"
        }
    }

    /// Scrolls the cards `step` points per frame from top to bottom; a frame = scroll + layout + display (what renders the
    /// loads and highlights that landed in the untimed pause before it).
    func scroll(step: CGFloat, wrapLines: Bool = false) async throws -> Frames {
        let files = (0 ..< 86).map { index in
            DiffFileSummary(path: String(format: "Sources/Module%d/File%02d.swift", index / 10, index),
                            status: .modified, additions: Self.sizes[index] / 2, deletions: Self.sizes[index] / 2, hash: "h\(index)")
        }
        let connection = Connection(files)
        let session = DiffSession(session: Self.session, source: { connection })
        session.start()
        defer { Task { await session.stop() } }
        var review = DiffReviewState()
        review.wrapLines = wrapLines
        let binding = Binding(get: { review }, set: { review = $0 })
        let host = NSHostingView(rootView: DiffSurfaceView(source: session, state: binding).frame(width: 1000, height: 800))
        let window = TestWindow(width: 1000, height: 800)
        window.contentView = host
        window.show()
        defer { window.close() }
        func settle(_ seconds: Double) async { host.layoutSubtreeIfNeeded(); await runMainLoop(for: seconds) }
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
        }
        for _ in 0 ..< 50 where session.files.isEmpty || scrollViews(in: host).isEmpty { await settle(0.1) }
        await settle(0.5)
        // The cards' scroll view: the tallest document.
        let scrollView = try #require(scrollViews(in: host).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        var frames = Frames()
        var offset: CGFloat = 0
        var frame = 0
        while frame < 4000 {
            let height = scrollView.documentView?.frame.height ?? 0
            if offset > height - scrollView.contentView.bounds.height { break }
            offset += step
            let start = ContinuousClock.now
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            frames.times.append((ContinuousClock.now - start) / .milliseconds(1))
            frame += 1
            // Untimed: loads and highlights land (main-actor jobs) before the next frame lays them out.
            await runMainLoop(for: 0.004)
        }
        print("DiffScrollBenchmark: loaded \(session.files.count)/\(files.count) files, scrolled \(Int(offset)) pt")
        return frames
    }

    @Test func scrollingThroughALargeDiff() async throws {
        _ = try await scroll(step: 200)  // warm up
        let fast = try await scroll(step: 120)
        print("DiffScrollBenchmark fast (120 pt/frame): \(fast.summary)")
        if ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK_QUICK"] == "1" { return }
        let slow = try await scroll(step: 60)
        print("DiffScrollBenchmark slow (60 pt/frame): \(slow.summary)")
        let wrapped = try await scroll(step: 120, wrapLines: true)
        print("DiffScrollBenchmark wrapped fast (120 pt/frame): \(wrapped.summary)")
    }
}
#endif
