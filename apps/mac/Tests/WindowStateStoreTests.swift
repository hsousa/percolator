import Foundation
import PercolatorClient
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct WindowStateStoreTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "percolator-windows-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "windows.json")
    }

    private func store(
        _ file: URL, claimWindow: Duration = .seconds(600), clock: any Clock<Duration> = ManualClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> WindowStateStore {
        WindowStateStore(file: file, claimWindow: claimWindow, clock: clock, now: now)
    }

    /// A scene state told apart by `n` (a draft's text).
    private func scene(_ n: Int) -> ClientSceneState { ClientSceneState(drafts: ["a": "\(n)"]) }

    private func encoded(_ n: Int) -> String { scene(n).encoded() }

    private func fileData(_ file: URL) -> Data? { FileManager.default.contents(atPath: file.path) }

    @Test func aSavedStateSurvivesAForceKillAndIsClaimedByTheFirstWindowWithoutAnId() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: id)
        first.flushNow()

        let relaunched = store(file)
        let resolved = relaunched.resolve(storedID: "", storedState: "")
        #expect(resolved == WindowStateStore.Resolved(id: id, state: encoded(1)))
    }

    /// `@SceneStorage` can lag the copy by the last change before a quit (it gets the string after the write).
    @Test func aWindowWithAStoredIdPrefersTheCopyOverItsSceneStorageState() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: id)
        first.flushNow()

        let resolved = store(file).resolve(storedID: id.uuidString, storedState: "scene")
        #expect(resolved == WindowStateStore.Resolved(id: id, state: encoded(1)))
    }

    @Test func aWindowWithAStoredIdAndNoCopyKeepsItsSceneStorageState() {
        let resolved = store(tempFile()).resolve(storedID: UUID().uuidString, storedState: "scene")
        #expect(resolved.state == "scene")
    }

    @Test func aStoredIdWithNoSceneStateFallsBackToTheCopy() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: id)
        first.flushNow()
        let resolved = store(file).resolve(storedID: id.uuidString, storedState: "")
        #expect(resolved.state == encoded(1))
    }

    @Test func eachEntryIsClaimedOnce() {
        let file = tempFile()
        let first = store(file)
        let a = first.resolve(storedID: "", storedState: "").id
        let b = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: a)
        first.save(scene(2), for: b)
        first.flushNow()

        let relaunched = store(file)
        let one = relaunched.resolve(storedID: "", storedState: "")
        let two = relaunched.resolve(storedID: "", storedState: "")
        let three = relaunched.resolve(storedID: "", storedState: "")
        #expect(Set([one.id, two.id]) == Set([a, b]))
        #expect(Set([one.state, two.state]) == [encoded(1), encoded(2)])
        #expect(three.state.isEmpty && ![a, b].contains(three.id))
    }

    @Test func unclaimedEntriesAreDroppedWhenClaimingEnds() {
        let file = tempFile()
        let first = store(file)
        let kept = first.resolve(storedID: "", storedState: "").id
        let stale = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: kept)
        first.save(scene(2), for: stale)
        first.flushNow()

        let relaunched = store(file)
        _ = relaunched.resolve(storedID: kept.uuidString, storedState: "")
        relaunched.endClaiming()
        relaunched.flushNow()
        #expect(relaunched.ids == [kept])
        #expect(store(file).ids == [kept], "the file lost it too")
    }

    @Test func afterClaimingEndsANewWindowDoesNotInheritAStaleState() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: id)
        first.flushNow()

        let relaunched = store(file)
        relaunched.endClaiming()
        let fresh = relaunched.resolve(storedID: "", storedState: "")
        #expect(fresh.state.isEmpty && fresh.id != id)
    }

    @Test func claimingEndsByItselfAfterTheClaimWindow() async {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: id)
        first.flushNow()

        let clock = ManualClock()
        let relaunched = store(file, claimWindow: .seconds(30), clock: clock)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(30))
        // Dropping the unclaimed entry schedules its (debounced) write: the claim period has ended once it sleeps.
        await clock.waitForSleepers(1)
        #expect(!relaunched.isClaiming)
        #expect(relaunched.ids.isEmpty)
        clock.advance(by: .milliseconds(500))
        relaunched.flushNow()
        #expect(store(file).ids.isEmpty, "the file lost it too")
    }

    @Test func aClosedWindowIsForgotten() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(1), for: id)
        first.flushNow()
        first.remove(id)
        first.flushNow()
        #expect(store(file).ids.isEmpty)
    }

    @Test func oldEntriesAreIgnoredAndTheCountIsCapped() {
        let file = tempFile()
        let long = Date(timeIntervalSince1970: 1_000_000)
        let first = store(file, now: { long })
        first.save(scene(1), for: UUID())
        first.flushNow()

        let later = long.addingTimeInterval(WindowStateStore.maxAge + 10)
        let second = store(file, now: { later })
        #expect(second.ids.isEmpty)

        for index in 0..<(WindowStateStore.maxEntries + 5) {
            second.save(scene(index), for: UUID())
        }
        second.flushNow()
        #expect(store(file, now: { later }).ids.count == WindowStateStore.maxEntries)
    }

    @Test func aNewerOrUnreadableFileIsNeverOverwritten() throws {
        let file = tempFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newer = Data(#"{"version":9,"windows":[]}"#.utf8)
        try newer.write(to: file)
        let refused = store(file)
        refused.save(scene(1), for: UUID())
        refused.flushNow()
        #expect(try Data(contentsOf: file) == newer)

        try Data("garbage".utf8).write(to: file)
        let unreadable = store(file)
        unreadable.save(scene(1), for: UUID())
        unreadable.flushNow()
        #expect(try Data(contentsOf: file) == Data("garbage".utf8))
    }

    // MARK: Debounced, off-main writes (#631)

    @Test func aSaveIsWrittenOnlyOnceTheDebounceEndsAndThenRestores() async {
        let file = tempFile()
        let clock = ManualClock()
        let first = store(file, clock: clock)
        first.endClaiming()
        let id = first.resolve(storedID: "", storedState: "").id
        let (strings, sink) = AsyncStream.makeStream(of: String.self)
        first.save(scene(1), for: id) { sink.yield($0) }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(499))
        #expect(clock.sleeperCount == 1)
        #expect(fileData(file) == nil, "nothing written inside the debounce")

        clock.advance(by: .milliseconds(1))
        var iterator = strings.makeAsyncIterator()
        #expect(await iterator.next() == encoded(1))
        let relaunched = store(file).resolve(storedID: "", storedState: "")
        #expect(relaunched == WindowStateStore.Resolved(id: id, state: encoded(1)))
    }

    @Test func savesInsideTheDebounceAreOneWriteOfTheLastState() async {
        let file = tempFile()
        let clock = ManualClock()
        let first = store(file, clock: clock)
        first.endClaiming()
        let id = UUID()
        let (strings, sink) = AsyncStream.makeStream(of: String.self)
        first.save(scene(1), for: id) { sink.yield($0) }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        first.save(scene(2), for: id) { sink.yield($0) }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        #expect(clock.sleeperCount == 1, "a newer save restarts the debounce")
        #expect(fileData(file) == nil)
        clock.advance(by: .milliseconds(200))
        var iterator = strings.makeAsyncIterator()
        #expect(await iterator.next() == encoded(2))
        first.flushNow()
        sink.finish()
        #expect(await iterator.next() == nil, "one write, the last state only")
        #expect(store(file).state(for: id) == encoded(2))
    }

    @Test func anEqualStateSchedulesNothing() async {
        let file = tempFile()
        let clock = ManualClock()
        let first = store(file, clock: clock)
        first.endClaiming()
        let id = UUID()
        first.save(scene(1), for: id)
        first.flushNow()
        first.save(scene(1), for: id)
        #expect(clock.sleeperCount == 0)
        #expect(!first.hasPendingWrite)
    }

    @Test func flushWritesBeforeTheDebounceEnds() async {
        let file = tempFile()
        let clock = ManualClock()
        let first = store(file, clock: clock)
        first.endClaiming()
        let id = UUID()
        let (strings, sink) = AsyncStream.makeStream(of: String.self)
        first.save(scene(1), for: id) { sink.yield($0) }
        await clock.waitForSleepers(1)
        first.flush()
        #expect(clock.sleeperCount == 0, "the debounce is cancelled")
        #expect(!first.hasPendingWrite)
        var iterator = strings.makeAsyncIterator()
        #expect(await iterator.next() == encoded(1))
        #expect(store(file).state(for: id) == encoded(1))
    }

    @Test func flushNowIsOnDiskWhenItReturnsAndTheNewestStateWins() async {
        let file = tempFile()
        let clock = ManualClock()
        let first = store(file, clock: clock)
        first.endClaiming()
        let id = UUID()
        let (strings, sink) = AsyncStream.makeStream(of: String.self)
        first.save(scene(1), for: id) { sink.yield($0) }
        first.flush()
        first.save(scene(2), for: id) { sink.yield($0) }
        first.flushNow()
        #expect(store(file).state(for: id) == encoded(2))
        #expect(clock.sleeperCount == 0)

        first.save(scene(3), for: id) { sink.yield($0) }
        first.flush()
        var iterator = strings.makeAsyncIterator()
        #expect(await iterator.next() == encoded(2), "the synchronous write delivers first")
        #expect(await iterator.next() == encoded(3), "the older queued write is never delivered after a newer one")
        #expect(store(file).state(for: id) == encoded(3))
    }

    @Test func flushNowWaitsForAWriteAlreadyHandedToTheWriter() {
        let file = tempFile()
        let first = store(file)
        first.endClaiming()
        let id = UUID()
        first.save(scene(1), for: id)
        first.flush()
        first.flushNow()
        #expect(store(file).state(for: id) == encoded(1), "on disk before quitting goes on")
    }

    @Test func aLoadedStateSavedUnchangedIsNotWrittenAgain() {
        let file = tempFile()
        let first = store(file)
        first.endClaiming()
        let id = UUID()
        first.save(scene(1), for: id)
        first.flushNow()

        let relaunched = store(file)
        relaunched.save(scene(1), for: id)
        #expect(!relaunched.hasPendingWrite)
        relaunched.save(scene(2), for: id)
        #expect(relaunched.hasPendingWrite)
    }

    @Test func callbacksOfWindowsCutByTheCapAreReleased() {
        final class Holder {}
        let file = tempFile()
        let first = store(file)
        first.endClaiming()
        weak var held: Holder?
        do {
            let holder = Holder()
            held = holder
            first.save(scene(0), for: UUID()) { [holder] _ in _ = holder }
        }
        for index in 1...WindowStateStore.maxEntries { first.save(scene(index), for: UUID()) }
        first.flushNow()
        #expect(held == nil)
    }

    /// The copy wins over `@SceneStorage` at launch, so a copy that could not be updated must not stay behind.
    @Test func aFailedWriteRemovesTheStaleCopy() {
        let file = tempFile()
        let first = store(file)
        first.endClaiming()
        let id = UUID()
        first.save(scene(1), for: id)
        first.flushNow()

        let failing = WindowStateStore(
            file: file, clock: ManualClock(), write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        var delivered: [String] = []
        failing.save(scene(2), for: id) { delivered.append($0) }
        failing.flushNow()
        #expect(fileData(file) == nil)
        #expect(delivered == [encoded(2)], "@SceneStorage still gets it")
    }

    @Test func aRemoveIsDebouncedAndForgetsTheCallback() async {
        let file = tempFile()
        let clock = ManualClock()
        let first = store(file, clock: clock)
        first.endClaiming()
        let id = UUID()
        let (strings, sink) = AsyncStream.makeStream(of: String.self)
        first.save(scene(1), for: id) { sink.yield($0) }
        first.flushNow()
        first.remove(id)
        await clock.waitForSleepers(1)
        #expect(store(file).ids == [id], "not written yet")
        clock.advance(by: .milliseconds(500))
        first.flushNow()
        #expect(store(file).ids.isEmpty)
        sink.finish()
        var iterator = strings.makeAsyncIterator()
        #expect(await iterator.next() == encoded(1))
        #expect(await iterator.next() == nil)
    }

    @Test func anUnwritableFileStillDeliversTheEncodedState() async throws {
        let file = tempFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newer = Data(#"{"version":9,"windows":[]}"#.utf8)
        try newer.write(to: file)
        let refused = store(file)
        let (strings, sink) = AsyncStream.makeStream(of: String.self)
        refused.save(scene(4), for: UUID()) { sink.yield($0) }
        refused.flush()
        var iterator = strings.makeAsyncIterator()
        #expect(await iterator.next() == encoded(4), "@SceneStorage still gets it")
        #expect(fileData(file) == newer)
    }

    @Test func aStateSavedThisRunIsResolvedByANewWindowWithItsId() {
        let file = tempFile()
        let first = store(file)
        let id = first.resolve(storedID: "", storedState: "").id
        first.save(scene(5), for: id)
        first.remove(id)
        first.save(scene(5), for: id)
        #expect(first.state(for: id) == encoded(5))
    }

    @Test func aMissingFileIsAnEmptyStore() {
        #expect(store(tempFile()).ids.isEmpty)
    }

    @Test func theFileLivesNextToHostsJsonAndAUnitTestRunGetsItsOwn() {
        let home = URL(filePath: "/tmp/h")
        let normal = LaunchOptions(arguments: [], environment: [:])
        #expect(AppModel.windowsFile(options: normal, home: home).path == "/tmp/h/windows.json")
        var unit = normal
        unit.isUnitTesting = true
        #expect(!AppModel.windowsFile(options: unit, home: home).path.hasPrefix("/tmp/h"))
    }
}
