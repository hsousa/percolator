#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Synchronization
import Testing
@testable import PercolatorUI

/// Main-thread hangs of the Diff tab with many files, some large (#1653): switching between two sessions' diffs, and
/// scrolling cards into view. Every stall of the main thread counts, also between frames (loads and highlights landing),
/// which `DiffScrollBenchmark` leaves out.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter DiffHangBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct DiffHangBenchmark {
    /// Changed lines per file: a branch with some files near the auto-collapse limit (400).
    nonisolated static let sizes: [Int] = (0 ..< 120).map { [380, 12, 60, 12, 250, 30, 12, 380, 120, 12][$0 % 10] }

    final class Connection: DiffConnection, @unchecked Sendable {
        let files: [DiffFileSummary] = DiffHangBenchmark.sizes.enumerated().map { index, size in
            DiffFileSummary(path: String(format: "Sources/Module%02d/File%03d.swift", index / 10, index), status: .modified,
                            additions: size / 2, deletions: size / 2, hash: "h\(index)")
        }
        func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
            (DiffSummary(sessionID: diff, revision: 1, base: "HEAD", files: files, truncated: false), AsyncStream { _ in })
        }
        func diffFile(session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
            let index = files.firstIndex { $0.path == path } ?? 0
            return DiffScrollBenchmark.file(session: session, path: path, hash: files[index].hash, changed: DiffHangBenchmark.sizes[index])
        }
        func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
            throw ProtocolError(code: .notFound, message: "No such side")
        }
        func unsubscribe(diff: SessionID, scope: DiffScope) async throws {}
        func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary {
            throw ProtocolError(code: .notFound, message: "No commit")
        }
    }

    /// How long the main thread takes to answer, asked again each millisecond from another thread: an answer later than
    /// a frame is a stall.
    final class Stalls: Sendable {
        private let times = Mutex<[Double]>([])
        private let running = Mutex(true)

        init() {
            Thread.detachNewThread { [self] in
                while running.withLock({ $0 }) {
                    let start = ContinuousClock.now
                    let answered = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async { answered.signal() }
                    answered.wait()
                    let waited = (ContinuousClock.now - start) / .milliseconds(1)
                    times.withLock { $0.append(waited) }
                    usleep(1000)
                }
            }
        }

        func stop() -> [Double] {
            running.withLock { $0 = false }
            return times.withLock { $0 }
        }
    }

    static func describe(_ stalls: [Double]) -> String {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
        let worst = stalls.sorted().suffix(5).reversed().map(number).joined(separator: ", ")
        return ">8.3 ms: \(stalls.filter { $0 > 8.3 }.count), >16.7 ms: \(stalls.filter { $0 > 16.7 }.count), "
            + "time in stalls >8.3 ms: \(number(stalls.filter { $0 > 8.3 }.reduce(0, +))) ms, worst [\(worst)]"
    }

    private func session() -> DiffSession {
        let connection = Connection()
        let session = DiffSession(session: DiffScrollBenchmark.session, source: { connection })
        session.start()
        return session
    }

    private func surface(_ session: DiffSession, id: Int) -> AnyView {
        AnyView(DiffSurfaceView(source: session).id(id).frame(width: 1000, height: 800))
    }

    private func frames(_ host: NSView, for seconds: Double) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await runMainLoop(for: 0.004)
        }
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
    }

    /// Eight switches, each to a session loaded anew (as `DiffTab` leases it).
    @Test func switchingSessions() async throws {
        let host = NSHostingView(rootView: AnyView(Color.clear.frame(width: 1000, height: 800)))
        let window = TestWindow(width: 1000, height: 800)
        window.contentView = host
        window.show()
        defer { window.close() }
        var all: [Double] = [], worst: [Double] = [], loaded = 0
        for round in 0 ..< 9 {
            let next = session()
            let stalls = Stalls()
            host.rootView = surface(next, id: round)
            await frames(host, for: 1.2)
            let times = stalls.stop()
            loaded = next.files.count
            await next.stop()
            if round == 0 { continue }  // warm up
            all += times
            worst.append(times.max() ?? 0)
        }
        print("DiffHangBenchmark switch (8, \(loaded) files loaded each): median worst stall "
            + "\(worst.sorted()[worst.count / 2].formatted(.number.precision(.fractionLength(1)))) ms, \(Self.describe(all))")
    }

    @Test func scrollingCardsIntoView() async throws {
        let session = session()
        let host = NSHostingView(rootView: surface(session, id: 0))
        let window = TestWindow(width: 1000, height: 800)
        window.contentView = host
        window.show()
        defer { window.close() }
        await frames(host, for: 1.5)
        let scrollView = try #require(scrollViews(in: host).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        let stalls = Stalls()
        var frame = 0
        var offset: CGFloat = 0
        while frame < 1500, offset < (scrollView.documentView?.frame.height ?? 0) - 800 {
            offset += 60
            frame += 1
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await runMainLoop(for: 0.004)
        }
        let times = stalls.stop()
        print("DiffHangBenchmark scroll (\(frame) frames of 60 pt, \(session.files.count) files): \(Self.describe(times))")
        await session.stop()
    }
}
#endif
