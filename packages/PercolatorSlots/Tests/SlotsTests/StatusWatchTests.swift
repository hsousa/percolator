import Foundation
@testable import Slots
import SlotsClient
import Synchronization
import Testing

/// Lines a `StatusWatch` emitted.
final class WatchLines: Sendable {
    private let state = Mutex<[String]>([])
    var all: [String] { state.withLock { $0 } }
    var statuses: [SlotsStatus] {
        all.compactMap { line in
            guard case .status(let status) = SlotsWatchLine.decode(line) else { return nil }
            return status
        }
    }
    func append(_ line: String) -> Bool {
        state.withLock { $0.append(line) }
        return true
    }
}

/// `xcslot watch`'s loop in process (the CLI adds stdout and parent-exit handling only).
@Suite(.timeLimit(.minutes(1))) struct StatusWatchTests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }
    static let environment = ["XCSLOT_MEMORY_PRESSURE": "normal", "XCSLOT_BUDGET": "1"]

    func enqueue(label: String = "job") throws -> HeldTicket {
        try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: label, command: ["make"])
    }

    func watch(_ lines: WatchLines, interval: Duration = TestTiming.beyondTheTimeLimit, beforeArming: (@Sendable () -> Void)? = nil) -> StatusWatch {
        StatusWatch(store: store, environment: Self.environment, interval: interval, beforeArming: beforeArming) { lines.append($0) }
    }

    @Test func oneLineNowThenOnePerChangeFromTheDirectoriesAlone() async throws {
        try enqueue().release()  // the pool's directories exist, so they are watched from the start
        let lines = WatchLines()
        let watch = watch(lines)
        defer { watch.stop() }
        #expect(await eventually { lines.statuses.count == 1 })
        #expect(lines.statuses.first?.pools.map(\.name) == ["xcode"] && lines.statuses.first?.pools.first?.waiting.isEmpty == true)
        let held = try enqueue(label: "queued")
        #expect(await eventually { lines.statuses.last?.pools.first?.waiting.map(\.label) == ["queued"] })
        #expect(lines.statuses.last?.pools.first?.waiting.first?.position == 1)
        held.release()
        #expect(await eventually { lines.statuses.last?.pools.first?.waiting.isEmpty == true })
        let all = lines.all
        #expect(zip(all, all.dropFirst()).allSatisfy { $0 != $1 }, "a line goes out only when it changed")
        #expect(all.allSatisfy { !$0.contains("\n") })
    }

    @Test func aChangeRightAfterTheFirstLineIsSeenHoweverSlowlyTheWatchStarts() async throws {
        try enqueue().release()
        let lines = WatchLines()
        let watch = watch(lines) { usleep(300_000) }  // no poll: only the sources can see the change
        defer { watch.stop() }
        #expect(await eventually { lines.statuses.count == 1 })
        let held = try enqueue(label: "racer")
        defer { held.release() }
        #expect(await eventually { lines.statuses.last?.pools.first?.waiting.map(\.label) == ["racer"] })
    }

    @Test func anUnchangedStorePrintsNothingMoreAcrossPolls() async throws {
        let held = try enqueue()
        defer { held.release() }
        let lines = WatchLines()
        let watch = watch(lines, interval: .milliseconds(20))
        defer { watch.stop() }
        #expect(await eventually { lines.all.count == 1 })
        #expect(await staysFalse(for: .milliseconds(300)) { lines.all.count > 1 })
    }

    private func mark(_ date: Date) throws {
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        let marker = root.url.appending(path: VMImagePlan.screenRunMarker)
        try Data().write(to: marker, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: marker.path)
    }

    private func screenRuns(_ lines: WatchLines) -> [Date] {
        lines.all.compactMap { line in
            guard case .screenRun(let event) = SlotsWatchLine.decode(line) else { return nil }
            return event.at
        }
    }

    @Test func aScreenRunOnRecordFollowsTheFirstStatusLine() async throws {
        try enqueue().release()
        try mark(Date(timeIntervalSince1970: 1_000))
        let lines = WatchLines()
        let watch = watch(lines, interval: .milliseconds(20))
        defer { watch.stop() }
        #expect(await eventually { lines.all.count == 2 })
        #expect(lines.all.first.map { SlotsWatchLine.decode($0) }.map { if case .status = $0 { true } else { false } } == true)
        #expect(screenRuns(lines) == [Date(timeIntervalSince1970: 1_000)])
        #expect(await staysFalse(for: .milliseconds(200)) { lines.all.count > 2 }, "once per run, however often it polls")
    }

    @Test func aNewScreenRunIsSeenFromTheRootAloneAndADeletedMarkerSaysNothing() async throws {
        try enqueue().release()
        let lines = WatchLines()
        let watch = watch(lines)  // no poll: only the sources
        defer { watch.stop() }
        #expect(await eventually { lines.all.count == 1 })
        #expect(screenRuns(lines).isEmpty)
        // The marker appears by rename, already dated (as an atomic write does).
        let staged = root.url.appending(path: ".staged")
        try Data().write(to: staged)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: staged.path)
        try FileManager.default.moveItem(at: staged, to: root.url.appending(path: VMImagePlan.screenRunMarker))
        #expect(await eventually { screenRuns(lines) == [Date(timeIntervalSince1970: 2_000)] })
        try FileManager.default.removeItem(at: root.url.appending(path: VMImagePlan.screenRunMarker))
        let held = try enqueue(label: "after")
        defer { held.release() }
        #expect(await eventually { lines.statuses.last?.pools.first?.waiting.map(\.label) == ["after"] })
        #expect(screenRuns(lines).count == 1)
    }

    @Test func anUnreadableStoreSaysSoOnceAndRecovers() async throws {
        // `pools` a file: listing it fails.
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        let pools = root.url.appending(path: "pools")
        try Data("x".utf8).write(to: pools)
        let lines = WatchLines()
        let watch = watch(lines, interval: .milliseconds(20))
        defer { watch.stop() }
        #expect(await eventually { !lines.all.isEmpty })
        guard case .unavailable(let unavailable) = SlotsWatchLine.decode(lines.all[0]) else { Issue.record("expected unavailable: \(lines.all)"); return }
        #expect(!unavailable.reason.isEmpty)
        #expect(await staysFalse(for: .milliseconds(200)) { lines.all.count > 1 }, "repeated only when the reason changes")
        try FileManager.default.removeItem(at: pools)
        let held = try enqueue()
        defer { held.release() }
        #expect(await eventually { lines.statuses.last?.pools.first?.waiting.count == 1 })
    }

    @Test func aPoolFilterAndStopping() async throws {
        let held = try enqueue()
        defer { held.release() }
        let lines = WatchLines()
        let watch = StatusWatch(store: store, environment: Self.environment, interval: .milliseconds(20), pool: "vm") { lines.append($0) }
        defer { watch.stop() }
        #expect(await eventually { lines.statuses.count == 1 })
        #expect(lines.statuses.first?.pools.map(\.name) == ["vm"], "listed without a directory, like status")
        #expect(lines.statuses.first?.pools.first?.waiting.isEmpty == true)
        watch.stop()
        let stoppedAt = lines.all.count
        let other = try store.enqueue(pool: "vm", weight: 1, identity: testIdentity, label: "vm", command: ["x"])
        defer { other.release() }
        #expect(await staysFalse(for: .milliseconds(200)) { lines.all.count > stoppedAt })
    }

    @Test func aFreshStoreStillListsTheXcodePool() async throws {
        // No `pools/` yet (a new home's store before its first run): clients still see a queue, as `status` shows one.
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        let lines = WatchLines()
        let watch = watch(lines)
        defer { watch.stop() }
        #expect(await eventually { lines.statuses.count == 1 })
        #expect(lines.statuses.first?.pools.map(\.name) == ["xcode"])
        #expect(lines.statuses.first?.pools.first?.budget == 1)
        #expect(lines.statuses.first?.pools.first?.running.isEmpty == true)
    }

    @Test func emitReturningFalseStopsIt() async throws {
        let held = try enqueue()
        defer { held.release() }
        let count = Counter()
        let watch = StatusWatch(store: store, environment: Self.environment, interval: .milliseconds(20)) { _ in
            count.increment()
            return false
        }
        defer { watch.stop() }
        #expect(await eventually { count.value == 1 })
        held.release()
        #expect(await staysFalse(for: .milliseconds(200)) { count.value > 1 })
    }
}
