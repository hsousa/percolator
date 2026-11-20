import CoreServices
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Under load fseventsd reports a fresh stream's changes seconds late and drops the ones made meanwhile, with no drop
/// flag, although `FSEventStreamStart` returned (#659): a young stream asks for rescans until it has proved live.
@Suite(.timeLimit(.minutes(1))) struct FileWatcherYouthTests {
    private static let rescan = FileEvents(paths: [], rescan: true)

    private final class Batches: Sendable {
        private let all = Mutex<[FileEvents]>([])
        func record(_ events: FileEvents) { all.withLock { $0.append(events) } }
        var list: [FileEvents] { all.withLock { $0 } }
        var count: Int { all.withLock { $0.count } }
    }

    /// The start seam stands in for fseventsd: the stream never runs, so every batch here is a timed rescan.
    private static func watcher(
        _ root: URL, clock: ManualClock, batches: Batches, start: @escaping @Sendable (FSEventStreamRef) -> Bool = { _ in true }
    ) -> FSEventsWatcher {
        FSEventsWatcher(root: root, latency: 0.05, clock: clock, start: start, onChange: { batches.record($0) })
    }

    @Test func aStreamThatHearsNothingRescansAtThreeTenAndThirtySecondsThenStops() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock(), batches = Batches()
        let watcher = Self.watcher(temp.url, clock: clock, batches: batches)
        defer { watcher.stop() }
        await watcher.started()
        for (step, gap) in [Duration.seconds(3), .seconds(7), .seconds(20)].enumerated() {
            await clock.waitForSleepers()
            clock.advance(by: gap - .milliseconds(1))
            #expect(await staysFalse(for: .milliseconds(100)) { batches.count > step })
            clock.advance(by: .milliseconds(1))
            #expect(await waitFor { batches.count == step + 1 })
        }
        #expect(batches.list == [Self.rescan, Self.rescan, Self.rescan])
        // Past the last one nothing sleeps and nothing more comes.
        #expect(await waitFor { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(600))
        #expect(await staysFalse(for: .milliseconds(100)) { batches.count > 3 })
    }

    /// The schedule counts from the end of the start, which took up to 8 s in fseventsd under load (#563).
    @Test func theRescansCountFromTheEndOfTheStart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let release = DispatchSemaphore(value: 0)
        let clock = ManualClock(), batches = Batches()
        let watcher = Self.watcher(temp.url, clock: clock, batches: batches, start: { _ in
            // Bounded: a test that never signals fails below instead of on the limit.
            _ = release.wait(timeout: .now() + 5)
            return true
        })
        defer { watcher.stop() }
        #expect(await staysFalse(for: .milliseconds(200)) { clock.sleeperCount > 0 })
        clock.advance(by: .seconds(5)) // time spent in the start
        release.signal()
        await watcher.started()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(2))
        #expect(await staysFalse(for: .milliseconds(100)) { batches.count > 0 })
        clock.advance(by: .seconds(1))
        #expect(await waitFor { batches.count == 1 })
    }

    @Test func aStopCancelsTheRescansStillToCome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock(), batches = Batches()
        let watcher = Self.watcher(temp.url, clock: clock, batches: batches)
        await watcher.started()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(3))
        #expect(await waitFor { batches.count == 1 })
        await clock.waitForSleepers()
        watcher.stop()
        #expect(await waitFor { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(600))
        #expect(await staysFalse(for: .milliseconds(100)) { batches.count > 1 })
    }

    /// A stop queued while the start is stuck in fseventsd: the start ending later schedules nothing.
    @Test func aStopBeforeTheStartEndsSchedulesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let release = DispatchSemaphore(value: 0)
        let ended = Atomic<Bool>(false)
        let clock = ManualClock(), batches = Batches()
        let watcher = Self.watcher(temp.url, clock: clock, batches: batches, start: { _ in
            _ = release.wait(timeout: .now() + 5)
            ended.store(true, ordering: .relaxed)
            return true
        })
        try #require(watcher.isWatching)
        watcher.stop()
        release.signal()
        #expect(await waitFor { ended.load(ordering: .relaxed) })
        #expect(await staysFalse(for: .milliseconds(200)) { clock.sleeperCount > 0 })
        clock.advance(by: .seconds(600))
        #expect(batches.count == 0)
    }

    /// A watch whose `onChange` is costly and whose reader re-reads anyway (CLI settings files: a re-probe launches the
    /// CLI) turns the young-stream handling off: no timed rescans, and its first callback isn't a rescan either.
    @Test func aWatchWithoutYouthRescansSchedulesNone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock(), batches = Batches()
        let watcher = FSEventsWatcher(
            root: temp.url, latency: 0.05, clock: clock, youthRescans: nil, start: { _ in true }, onChange: { batches.record($0) }
        )
        defer { watcher.stop() }
        await watcher.started()
        #expect(await staysFalse(for: .milliseconds(200)) { clock.sleeperCount > 0 })
        clock.advance(by: .seconds(600))
        #expect(batches.count == 0)
        #expect(FSEventsWatching(youthRescans: nil).youthRescans == nil)
        #expect(FSEventsWatching().youthRescans == FSEventsWatcher.youthRescans)
    }

    /// The first callback proves the stream live: it cancels the timed rescans and is itself a rescan (the changes made
    /// before it may have been dropped); later callbacks pass through.
    @Test func theFirstCallbackCancelsTheTimedRescansAndOnlyItAsksForOne() async throws {
        let clock = ManualClock()
        let fired = Atomic<Int>(0)
        let youth = StreamYouth(clock: clock, rescans: FSEventsWatcher.youthRescans) { fired.add(1, ordering: .relaxed) }
        youth.begin()
        await clock.waitForSleepers()
        #expect(youth.observe())
        #expect(await waitFor { clock.sleeperCount == 0 })
        #expect(!youth.observe())
        clock.advance(by: .seconds(600))
        youth.begin() // a second begin after the stream proved live schedules nothing
        #expect(await staysFalse(for: .milliseconds(100)) { clock.sleeperCount > 0 || fired.load(ordering: .relaxed) > 0 })
    }

    @Test func theFirstBatchAsksForARescanEvenWithNothingRelevantInIt() {
        let some = FileEvents(paths: ["/w/a"])
        #expect(FSEventsWatcher.batch(nil, first: true) == Self.rescan)
        #expect(FSEventsWatcher.batch(some, first: true) == FileEvents(paths: ["/w/a"], rescan: true))
        #expect(FSEventsWatcher.batch(some, first: false) == some)
        #expect(FSEventsWatcher.batch(nil, first: false) == nil)
    }
}
