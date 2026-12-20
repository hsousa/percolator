import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// #732: one agent's layouts (ADR 0014): built off main, newest rows first, cached by (row, context) at a version, stale
/// results dropped.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptLayoutStoreTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func context(width: Double) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: false)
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

    /// Each `layOutNow` build on a thread of its own: a global queue other suites hold up in a loaded full run kept the
    /// 30 s budget from seeing three tiny builds, and main from every other test (#1505).
    static let ownThread: TranscriptLayoutStore.NowStart = { work in Thread(block: work).start() }

    /// `layOutNow` layouts that block until the test opens them: where a build ends relative to main's wait is the
    /// test's choice, not the scheduler's (#1453). Open before the test ends.
    final class NowLatch: Sendable {
        private let condition = NSCondition()
        private let state = Mutex(false)

        func open() {
            condition.lock()
            state.withLock { $0 = true }
            condition.broadcast()
            condition.unlock()
        }

        var layout: TranscriptLayoutStore.NowLayout {
            { row, version, context, _ in
                self.condition.lock()
                while !self.state.withLock({ $0 }) { self.condition.wait() }
                self.condition.unlock()
                return TranscriptLayoutStoreTests.layout(row, version, context)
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

    /// A resize step lays the rows in view out at once: there on return, a queued build of the same version never runs,
    /// another window waiting on it learns it landed, the asker's own earlier callback isn't called (it reads them now).
    @Test func layOutNowLaysOutAtOnceAndServesWhatWasQueued() async throws {
        let store = TranscriptLayoutStore(nowStart: Self.ownThread)
        let rows = Self.rows(3)
        let versioned = rows.map { ($0, TranscriptItem.row($0).contentVersion) }
        let me = NSObject(), other = NSObject()
        var mine: [String] = [], others: [String] = []
        store.holdsBuilds = true
        store.request(rows, in: Self.context, for: me) { mine.append($0) }
        store.request([rows[0]], in: Self.context, for: other) { others.append($0) }
        let built = store.layOutNow(versioned, in: Self.context, for: me, budget: .seconds(30)) { mine.append($0) }
        #expect(built == ["r0", "r1", "r2"])
        #expect(rows.allSatisfy { store.layout(for: $0, in: Self.context) != nil }, "laid out before returning")
        #expect(others == ["r0"], "the other window learns it landed")
        #expect(mine.isEmpty)
        store.holdsBuilds = false
        #expect(store.isIdle, "nothing left queued")
        #expect(store.rowBuilds == 3)
        let again = store.layOutNow(versioned, in: Self.context, for: me, budget: .seconds(30)) { _ in }
        #expect(again.isEmpty, "laid out already: nothing builds")
    }

    /// Rows not done within the budget land after the step, as a build does.
    @Test func layOutNowLandsWhatMissedTheBudgetLater() async {
        let latch = NowLatch()
        let store = TranscriptLayoutStore(nowLayout: latch.layout, nowStart: Self.ownThread)
        let rows = Self.rows(4)
        var landed = Set<String>()
        let built = store.layOutNow(rows.map { ($0, TranscriptItem.row($0).contentVersion) }, in: Self.context, budget: .zero) {
            landed.insert($0)
        }
        #expect(built.isEmpty, "no build finished within a zero budget")
        latch.open()
        #expect(await waitUntil { landed == ["r0", "r1", "r2", "r3"] })
        #expect(rows.allSatisfy { store.layout(for: $0, in: Self.context) != nil })
        #expect(store.rowBuilds == 4)
    }

    /// A row still laying out for an earlier step isn't started again; the newest step's ask starts once that build
    /// ends and lands (#resize: a slow row in view still gets the width the drag rests at).
    @Test func layOutNowDefersARowStillLayingOut() async {
        let latch = NowLatch()
        let store = TranscriptLayoutStore(nowLayout: latch.layout, nowStart: Self.ownThread)
        let row = Self.rows(1)[0]
        let versioned = [(row, TranscriptItem.row(row).contentVersion)]
        let first = Self.context(width: 500), second = Self.context(width: 480)
        var landed: [String] = []
        #expect(store.layOutNow(versioned, in: first, budget: .zero) { _ in }.isEmpty, "no wait: lands later")
        let deferred = store.layOutNow(versioned, in: second, budget: .zero) { landed.append($0) }
        #expect(deferred.isEmpty, "not started while the first build runs")
        #expect(store.nowStarts == 1, "the second ask waits for the first build")
        latch.open()
        #expect(await waitUntil { store.layout(for: row, in: second) != nil }, "the deferred ask lands")
        #expect(landed == ["r0"])
        #expect(await waitUntil { store.isIdle })
        #expect(store.rowBuilds == 2, "one build per ask, none piled up")
    }

    /// An injected build (tests) only lays out off main: `layOutNow` leaves its rows to it.
    @Test func layOutNowNeedsTheBuiltInBuilder() {
        let recorder = Recorder()
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: recorder.build)
        let row = Self.rows(1)[0]
        #expect(store.layOutNow([(row, 1)], in: Self.context, budget: .seconds(1)) { _ in }.isEmpty)
        #expect(store.rowBuilds == 0)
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

    /// Two windows showing the agent at one width ask for the same rows: each is told when they land, once.
    @Test func everyRequesterOfARowLearnsItLanded() async {
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: Recorder().build)
        store.holdsBuilds = true
        let rows = Self.rows(2)
        final class Window {}
        let (first, second) = (Window(), Window())
        var landed: [String: [String]] = [:]
        store.request(rows, in: Self.context, for: first) { landed["first", default: []].append($0) }
        store.request(rows, in: Self.context, for: second) { landed["second", default: []].append($0) }
        store.request(rows, in: Self.context, for: first) { landed["first", default: []].append($0) }
        store.holdsBuilds = false
        #expect(await waitUntil { store.isIdle })
        #expect(landed["first"]?.sorted() == ["r0", "r1"])
        #expect(landed["second"]?.sorted() == ["r0", "r1"])
        withExtendedLifetime((first, second)) {}
    }

    /// A window's context is never evicted while that window still shows it: another window's resize steps through
    /// more widths than `maxContexts`, and the first window's queued rows still land and stay.
    @Test func aResizeInOneWindowLeavesAnotherWindowsContextAlone() async {
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: Recorder().build)
        store.holdsBuilds = true
        final class Window {}
        let (shown, resizing) = (Window(), Window())
        let rows = Self.rows(2)
        let kept = Self.context(width: 700)
        var landed: [String] = []
        store.request(rows, in: kept, for: shown) { landed.append($0) }
        for step in 0 ... TranscriptLayoutStore.maxContexts + 1 {
            store.request(rows, in: Self.context(width: 300 + Double(step) * 10), for: resizing) { _ in }
        }
        store.holdsBuilds = false
        #expect(await waitUntil { store.isIdle })
        #expect(landed.sorted() == ["r0", "r1"])
        #expect(rows.allSatisfy { store.layout(for: $0, in: kept) != nil })
        withExtendedLifetime((shown, resizing)) {}
    }

    /// A window that is gone holds no context: its widths go like any other once past the limit.
    @Test func aGoneWindowsContextCanGo() async {
        let store = TranscriptLayoutStore(build: Recorder().build)
        let row = Self.rows(1)
        let first = Self.context(width: 700)
        do {
            final class Window {}
            let gone = Window()
            store.request(row, in: first, for: gone) { _ in }
            #expect(await waitUntil { store.isIdle })
        }
        for step in 0 ..< TranscriptLayoutStore.maxContexts {
            store.request(row, in: Self.context(width: 300 + Double(step) * 10)) { _ in }
            #expect(await waitUntil { store.isIdle })
        }
        #expect(store.layout(for: row[0], in: first) == nil)
    }

    /// One window back at the laid-out version must not cancel another window's newer version laying out.
    @Test func aHitForOneWindowKeepsAnothersNewerVersionLayingOut() async {
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: Recorder().build)
        final class Window {}
        let (behind, ahead) = (Window(), Window())
        let old = TranscriptRow.text(id: "r", text: "old", isStreaming: true)
        let new = TranscriptRow.text(id: "r", text: "old and new", isStreaming: true)
        store.request([old], in: Self.context, for: behind) { _ in }
        #expect(await waitUntil { store.isIdle })
        store.holdsBuilds = true
        var aheadLanded: [String] = []
        store.request([new], in: Self.context, for: ahead) { aheadLanded.append($0) }
        store.request([old], in: Self.context, for: behind) { _ in }
        store.holdsBuilds = false
        #expect(await waitUntil { store.isIdle })
        #expect(store.layout(for: new, in: Self.context) != nil)
        #expect(aheadLanded == ["r"])
        withExtendedLifetime((behind, ahead)) {}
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

    /// Back to the laid-out version while a newer one is still queued: the queued build never runs.
    @Test func aQueuedBuildSupersededByTheLaidOutVersionNeverRuns() async {
        let recorder = Recorder()
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: recorder.build)
        let old = TranscriptRow.text(id: "r", text: "old", isStreaming: true)
        let new = TranscriptRow.text(id: "r", text: "old and new", isStreaming: true)
        store.request([old], in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        store.holdsBuilds = true
        store.request([new], in: Self.context) { _ in }
        store.request([old], in: Self.context) { _ in }
        #expect(store.isIdle, "nothing left queued")
        store.holdsBuilds = false
        #expect(await waitUntil { store.isIdle })
        #expect(recorder.order == ["r"], "only the first build")
        #expect(store.layout(for: old, in: Self.context) != nil)
    }

    /// A version asked again while it still lays out (a newer one asked in between): its running build lands, no second
    /// build of it is queued, and the newer queued one never runs.
    @Test func aVersionAskedAgainWhileLayingOutBuildsOnce() async {
        let gate = Gate()
        let built = Mutex<[String]>([])
        let store = TranscriptLayoutStore(maxConcurrent: 1) { row, version, context, _ in
            built.withLock { $0.append(row.id) }
            await gate.wait()
            return Self.layout(row, version, context)
        }
        let first = TranscriptRow.text(id: "r", text: "one", isStreaming: true)
        let second = TranscriptRow.text(id: "r", text: "one two", isStreaming: true)
        var landed: [String] = []
        store.request([first], in: Self.context) { landed.append($0) }
        #expect(await waitUntil { gate.waiting == 1 })
        store.request([second], in: Self.context) { landed.append($0) }
        store.request([first], in: Self.context) { landed.append($0) }
        gate.open()
        #expect(await waitUntil { store.isIdle })
        #expect(built.withLock { $0 }.count == 1, "the running build serves the re-ask")
        #expect(store.layout(for: first, in: Self.context) != nil)
        #expect(landed == ["r"])
    }

    /// A host that already holds each row's version passes it: the store lays out at that version, hashing nothing.
    @Test func aRequestWithVersionsLaysOutAtThem() async {
        let store = TranscriptLayoutStore(build: Recorder().build)
        let rows = Self.rows(2)
        store.request(rows.enumerated().map { ($1, 100 + $0) }, in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(store.layout(id: "r0", version: 100, in: Self.context) != nil)
        #expect(store.layout(id: "r1", version: 101, in: Self.context) != nil)
    }

    /// Rows gone from the transcript (a rewind, a replaced streaming row) are let go, with what they queued.
    @Test func retainLetsGoOfRowsNoLongerShown() async {
        let recorder = Recorder()
        let store = TranscriptLayoutStore(maxConcurrent: 1, build: recorder.build)
        let rows = Self.rows(3)
        store.request(Array(rows.prefix(2)), in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        store.holdsBuilds = true
        store.request([rows[2]], in: Self.context) { _ in }
        final class Window {}
        let window = Window()
        store.retain(ids: ["r0"], for: window)
        #expect(store.isIdle, "the gone row's queued build is dropped")
        store.holdsBuilds = false
        #expect(await waitUntil { store.isIdle })
        #expect(store.layout(for: rows[0], in: Self.context) != nil)
        #expect(store.layout(for: rows[1], in: Self.context) == nil)
        #expect(store.layout(for: rows[2], in: Self.context) == nil)
        #expect(recorder.order == ["r1", "r0"])
        withExtendedLifetime(window) {}
    }

    /// Two windows on one agent showing different rows (one loaded earlier ones): a row goes only when neither shows it,
    /// and a gone window's rows stop counting.
    @Test func retainKeepsRowsAnotherWindowShows() async {
        let store = TranscriptLayoutStore(build: Recorder().build)
        let rows = Self.rows(3)
        store.request(rows, in: Self.context) { _ in }
        #expect(await waitUntil { store.isIdle })
        final class Window {}
        let older = Window()
        store.retain(ids: ["r0", "r1", "r2"], for: older)
        do {
            let newer = Window()
            store.retain(ids: ["r2"], for: newer)
            #expect(rows.allSatisfy { store.layout(for: $0, in: Self.context) != nil }, "the older window still shows them")
            store.retain(ids: ["r1", "r2"], for: older)
            #expect(store.layout(for: rows[0], in: Self.context) == nil)
            #expect(store.layout(for: rows[1], in: Self.context) != nil)
            withExtendedLifetime(newer) {}
        }
        let third = Window()
        store.retain(ids: ["r2"], for: third)
        store.retain(ids: ["r2"], for: older)
        #expect(store.layout(for: rows[1], in: Self.context) == nil)
        #expect(store.layout(for: rows[2], in: Self.context) != nil)
        withExtendedLifetime((older, third)) {}
    }

    /// #742: every row kind lays out (unrecognized output included), once per version.
    @Test func everyRowKindLaysOutOnce() async {
        let store = TranscriptLayoutStore()
        let notice = TranscriptRow.notice(id: "p", .string("unrecognized"))
        var landed: [String] = []
        store.request([notice], in: Self.context) { landed.append($0) }
        #expect(store.layout(for: notice, in: Self.context) == nil, "not laid out before it lands")
        #expect(await waitUntil { store.isIdle })
        #expect(landed == ["p"])
        #expect(store.layout(for: notice, in: Self.context) != nil)
        store.request([notice], in: Self.context) { _ in }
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

    /// A streaming reply's parser (#738) lives while its row is kept, a subagent's nested reply's too: a row no window
    /// shows any more drops its parser right away, a sweep keeps every kept layout's, closing drops all.
    @Test func streamingParsersGoWithTheirRows() async {
        let store = TranscriptLayoutStore()
        let owner = NSObject()
        let child = TranscriptRow.text(id: "c", text: "Child", isStreaming: true)
        let tool = ToolRow(id: "s", name: "Task", input: .object(["description": .string("review")]), result: nil,
                           children: [child], activity: nil)
        let rows: [TranscriptRow] = [.text(id: "a", text: "A", isStreaming: true), .text(id: "b", text: "B", isStreaming: true),
                                     .tool(tool)]
        store.request(rows, in: Self.context, for: owner) { _ in }
        #expect(await waitUntil { store.isIdle })
        #expect(store.streamCount == 3)
        store.retain(ids: ["a", "s"], for: owner)
        #expect(store.streamCount == 2, "b is gone")
        store.sweepNow()
        #expect(store.streamCount == 2, "the nested reply's parser stays with its tool row")
        store.close()
        #expect(store.streamCount == 0)
    }
}

/// Whether the caller runs on the main thread (callable from async code, unlike `Thread.isMainThread`).
nonisolated func isMainThread() -> Bool { Thread.isMainThread }
