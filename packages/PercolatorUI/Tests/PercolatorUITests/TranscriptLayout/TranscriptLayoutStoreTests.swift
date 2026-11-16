import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// #732: one agent's layouts (ADR 0014): built off main, newest rows first, cached by (row, context) at a version, stale
/// results dropped.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptLayoutStoreTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: 14, linkingFiles: false)

    static func context(width: Double) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: width, bodySize: 14, linkingFiles: false)
    }

    static func rows(_ count: Int) -> [TranscriptRow] {
        (0 ..< count).map { .text(id: "r\($0)", text: "reply \($0)", isStreaming: false) }
    }

    nonisolated static func layout(_ row: TranscriptRow, _ version: Int, _ context: TranscriptLayoutContext, height: Double = 10) -> RowLayout {
        RowLayout(id: row.id, version: version, context: context, pieces: [], height: height)
    }

    /// A build that records the rows it laid out, in order, and whether it ran on the main thread.
    final class Recorder: Sendable {
        let built = Mutex<[String]>([])
        let onMain = Mutex(false)

        var build: TranscriptLayoutStore.Build {
            { row, version, context, _ in
                self.built.withLock { $0.append(row.id) }
                if isMainThread() { self.onMain.withLock { $0 = true } }
                return TranscriptLayoutStoreTests.layout(row, version, context)
            }
        }

        var order: [String] { built.withLock { $0 } }
    }

    /// Builds that wait until the test opens them; counts how many are waiting at once.
    final class Gate: Sendable {
        private let state = Mutex((open: false, waiting: 0))

        var waiting: Int { state.withLock { $0.waiting } }
        func open() { state.withLock { $0.open = true } }

        func wait() async {
            state.withLock { $0.waiting += 1 }
            defer { state.withLock { $0.waiting -= 1 } }
            while !state.withLock({ $0.open }) {
                do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
            }
        }
    }

    @Test func rowsLayOutOffMainNewestFirstAndLandOnMain() async {
        let recorder = Recorder()
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: recorder.build)
        var landed: [String] = []
        let rows = Self.rows(5)
        store.request(rows, in: Self.context) { landed.append($0) }
        #expect(await waitUntil { store.isIdle })
        #expect(recorder.order == ["r4", "r3", "r2", "r1", "r0"], "bottom-first")
        #expect(landed == ["r4", "r3", "r2", "r1", "r0"])
        #expect(!recorder.onMain.withLock { $0 })
        #expect(rows.allSatisfy { store.layout(for: $0, in: Self.context)?.height == 10 })
        #expect(store.rowBuilds == 5)
    }

    @Test func rowsLayOutInParallelUpToTheLimit() async {
        let gate = Gate()
        let store = TranscriptLayoutStore(maxConcurrent: 3) { row, version, context, _ in
            await gate.wait()
            return Self.layout(row, version, context)
        }
        store.request(Self.rows(8), in: Self.context) { _ in }
        #expect(await waitUntil { gate.waiting == 3 }, "three at once")
        gate.open()
        #expect(await waitUntil { store.isIdle })
        #expect(store.rowBuilds == 8)
    }

    /// A switch back to a warm agent: every row's layout is cached, nothing builds.
    @Test func aSecondRequestForTheSameRowsBuildsNothing() async {
        let store = TranscriptLayoutStore()
        let rows = Self.rows(20)
        store.request(rows, in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        let built = store.rowBuilds
        let pieces = store.pieceBuilds
        #expect(built == 20)
        var landed = 0
        store.request(rows, in: Self.context) { _ in landed += 1 }
        #expect(store.isIdle, "all hits: nothing starts")
        #expect(store.rowBuilds == built)
        #expect(store.pieceBuilds == pieces)
        #expect(landed == 0, "hits are read with layout(for:in:), never re-delivered")
    }

    @Test func aChangedRowOrWidthLaysOutAgain() async throws {
        let store = TranscriptLayoutStore()
        let row = TranscriptRow.text(id: "r", text: "- a\n- b", isStreaming: true)
        store.request([row], in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        let grown = TranscriptRow.text(id: "r", text: "- a\n- b\n- c", isStreaming: true)
        #expect(store.layout(for: grown, in: Self.context) == nil, "another version is not this layout")
        store.request([grown], in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(store.rowBuilds == 2)
        #expect(store.pieceBuilds == 3, "only the new item laid out")
        #expect(store.layout(for: row, in: Self.context) == nil, "one version kept per row and context")
        let narrow = Self.context(width: 300)
        store.request([grown], in: narrow) { _ in }
        #expect(await waitUntil { store.isIdle })
        let layout = try #require(store.layout(for: grown, in: narrow))
        #expect(layout.context == narrow)
        #expect(store.pieceBuilds == 6)
    }

    /// Two windows on one agent at two widths: each keeps its layouts, neither lays the other's out again.
    @Test func twoContextsKeepTheirOwnLayouts() async {
        let store = TranscriptLayoutStore()
        let rows = Self.rows(3)
        let wide = Self.context(width: 700), narrow = Self.context(width: 400)
        store.request(rows, in: wide) { _ in }
        store.request(rows, in: narrow) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(rows.allSatisfy { store.layout(for: $0, in: wide) != nil && store.layout(for: $0, in: narrow) != nil })
        store.request(rows, in: wide) { _ in }
        store.request(rows, in: narrow) { _ in }
        #expect(store.rowBuilds == 6)
    }

    /// Past `maxContexts` the least recently asked context's layouts go (a resize leaves its widths behind).
    @Test func theOldestContextIsDroppedPastTheLimit() async {
        let store = TranscriptLayoutStore()
        let row = Self.rows(1)
        let widths = (0 ... TranscriptLayoutStore.maxContexts).map { Self.context(width: 300 + Double($0) * 50) }
        for context in widths {
            store.request(row, in: context) { _ in }
            #expect(await waitUntil { store.isIdle })
        }
        #expect(store.layout(for: row[0], in: widths[0]) == nil)
        #expect(widths.dropFirst().allSatisfy { store.layout(for: row[0], in: $0) != nil })
    }

    /// A row that changed while its old version was queued: the old build never runs, only the newest lands.
    @Test func aSupersededQueuedBuildNeverRuns() async {
        let recorder = Recorder()
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: recorder.build)
        store.holdsBuilds = true
        let old = TranscriptRow.text(id: "r", text: "old", isStreaming: true)
        let new = TranscriptRow.text(id: "r", text: "old and new", isStreaming: true)
        var landed: [String] = []
        store.request([old], in: Self.context) { landed.append($0) }
        store.request([new], in: Self.context) { landed.append($0) }
        store.holdsBuilds = false
        #expect(await waitUntil { store.isIdle })
        #expect(store.layout(for: new, in: Self.context) != nil)
        #expect(store.layout(for: old, in: Self.context) == nil)
        #expect(landed == ["r"], "only the newest lands")
        #expect(recorder.order == ["r"])
    }

    @Test func aResultLandingAfterANewerRequestIsDropped() async {
        let gate = Gate()
        let calls = Mutex(0)
        let store = TranscriptLayoutStore(maxConcurrent: 2) { row, version, context, _ in
            let first = calls.withLock { value -> Bool in
                value += 1
                return value == 1
            }
            if first { await gate.wait() }
            return Self.layout(row, version, context, height: first ? 1 : 2)
        }
        let old = TranscriptRow.text(id: "r", text: "old", isStreaming: true)
        let new = TranscriptRow.text(id: "r", text: "newer", isStreaming: true)
        store.request([old], in: Self.context) { _ in }
        #expect(await waitUntil { gate.waiting == 1 })
        store.request([new], in: Self.context) { _ in }
        #expect(await waitUntil { store.layout(for: new, in: Self.context) != nil })
        gate.open()
        #expect(await waitUntil { store.isIdle })
        #expect(store.layout(for: new, in: Self.context)?.height == 2)
        #expect(store.layout(for: old, in: Self.context) == nil)
    }

    /// Back to the laid-out version while a newer one lays out: the newer result must not land over it.
    @Test func askingAgainForTheLaidOutVersionCancelsANewerOneInFlight() async {
        let gate = Gate()
        let calls = Mutex(0)
        let store = TranscriptLayoutStore(maxConcurrent: 1) { row, version, context, _ in
            if calls.withLock({ value -> Int in
                value += 1
                return value
            }) == 2 { await gate.wait() }
            return Self.layout(row, version, context)
        }
        let first = TranscriptRow.text(id: "r", text: "one", isStreaming: false)
        let second = TranscriptRow.text(id: "r", text: "two", isStreaming: false)
        var landed: [String] = []
        store.request([first], in: Self.context) { landed.append($0) }
        #expect(await waitUntil { store.isIdle })
        store.request([second], in: Self.context) { landed.append($0) }
        #expect(await waitUntil { gate.waiting == 1 })
        store.request([first], in: Self.context) { landed.append($0) }
        gate.open()
        #expect(await waitUntil { store.isIdle })
        #expect(store.layout(for: first, in: Self.context) != nil)
        #expect(store.layout(for: second, in: Self.context) == nil)
        #expect(landed == ["r"], "only the first landing")
    }

    @Test func aRowNotCustomDrawnIsCachedAsNoLayout() async {
        let store = TranscriptLayoutStore()
        let prompt = TranscriptRow.prompt(UserMessage(id: "p", text: "hi", parentToolUseID: nil))
        var landed: [String] = []
        store.request([prompt], in: Self.context) { landed.append($0) }
        #expect(!store.isResolved(prompt, in: Self.context))
        #expect(await waitUntil { store.isIdle })
        #expect(landed == ["p"], "the host learns the row stays a SwiftUI cell")
        #expect(store.layout(for: prompt, in: Self.context) == nil)
        #expect(store.isResolved(prompt, in: Self.context))
        store.request([prompt], in: Self.context) { _ in }
        #expect(store.rowBuilds == 1)
    }

    @Test func aClosedStoreDeliversNothingMore() async {
        let gate = Gate()
        let store = TranscriptLayoutStore(maxConcurrent: 1) { row, version, context, _ in
            await gate.wait()
            return Self.layout(row, version, context)
        }
        var landed = 0
        store.request(Self.rows(3), in: Self.context) { _ in landed += 1 }
        #expect(await waitUntil { gate.waiting == 1 })
        store.close()
        #expect(store.isClosed)
        gate.open()
        #expect(await waitUntil { store.isIdle })
        #expect(landed == 0)
        #expect(store.layout(for: Self.rows(3)[2], in: Self.context) == nil)
        store.request(Self.rows(1), in: Self.context) { _ in landed += 1 }
        #expect(store.isIdle, "a closed store builds nothing")
    }

    /// Pieces no kept row uses any more are let go by a sweep; sweeps run once the cache has grown, not per landing.
    @Test func piecesOfReplacedRowsAreSwept() async {
        let store = TranscriptLayoutStore()
        store.request([.text(id: "r", text: "- a\n- b", isStreaming: true)], in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        store.request([.text(id: "r", text: "- c", isStreaming: true)], in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(store.pieceCount == 3, "under the sweep threshold: nothing swept yet")
        store.sweepNow()
        #expect(store.pieceCount == 1)
        let many = (0 ..< TranscriptLayoutStore.minSweepCount).map { TranscriptRow.text(id: "m\($0)", text: "m \($0)", isStreaming: false) }
        store.request(many, in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(store.pieceCount == TranscriptLayoutStore.minSweepCount + 1, "all used: the sweep kept every piece")
        // The next sweep waits until the cache doubles what that sweep kept (65 -> 130): 64 changed rows + 1 new.
        let changed = many.map { TranscriptRow.text(id: $0.id, text: "changed \($0.id)", isStreaming: false) }
        store.request(changed + [.text(id: "x", text: "x", isStreaming: false)], in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(store.pieceCount == TranscriptLayoutStore.minSweepCount + 2, "the old 64 swept")
    }
}

/// Whether the caller runs on the main thread (callable from async code, unlike `Thread.isMainThread`).
nonisolated func isMainThread() -> Bool { Thread.isMainThread }
