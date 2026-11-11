import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor
@Suite(.timeLimit(.minutes(1))) struct FilesSessionTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func dir(_ name: String) -> FileEntry { FileEntry(name: name, kind: .dir) }
    static func file(_ name: String) -> FileEntry { FileEntry(name: name, kind: .file, size: 1) }

    private func make(_ source: FakeFilesSource) -> FilesSession {
        FilesSession(session: Self.session, source: { source }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 500 where !condition() { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
    }

    /// A started session whose root is listed, plus the feed of its first stream.
    private func started(_ source: FakeFilesSource) async -> (FilesSession, AsyncStream<FilesChanged>.Continuation) {
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let files = make(source)
        files.start()
        await waitUntil { files.listings[""] != nil }
        return (files, feed)
    }

    @Test func startFollowsAndListsTheRoot() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("Sources"), Self.file("README.md")]])
        let (files, feed) = await started(source)
        #expect(files.phase == .live)
        #expect(files.listings[""] == .loaded([Self.dir("Sources"), Self.file("README.md")]))
        feed.finish()
        await files.stop()
        #expect(source.unsubscribes == 1)
        #expect(files.listings.isEmpty)
    }

    @Test func aCancelledLoadIsListedAgainForTheCallersThatWaitedOnIt() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("Sources")], "Sources": [Self.file("a.swift")]])
        let (files, feed) = await started(source)
        source.holdList("Sources")
        let owner = Task { await files.load("Sources") }
        await waitUntil { source.isListHeld }
        // Deduped against the owner's load: returns at once.
        await files.load("Sources")
        owner.cancel()
        source.releaseList("Sources")
        await owner.value
        await waitUntil { files.listings["Sources"] != nil }
        #expect(files.listings["Sources"] == .loaded([Self.file("a.swift")]))
        #expect(source.listCalls.filter { $0 == "Sources" }.count == 2)
        feed.finish()
        await files.stop()
    }

    @Test func aChangeReListsOnlyLoadedFoldersAndReportsIt() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("Sources"), Self.dir("docs")], "Sources": [Self.file("a.swift")], "docs": [Self.file("x.md")]])
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let files = make(source)
        let changes = Log<FilesSession.Change>()
        _ = files.observe { changes.record($0) }
        files.start()
        await waitUntil { files.listings[""] != nil }
        await files.load("Sources")

        source.setTree(["": [Self.dir("Sources"), Self.dir("docs")], "Sources": [Self.file("a.swift"), Self.file("b.swift")], "docs": [Self.file("x.md")]])
        let before = source.listCalls.count
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["Sources", "docs"]))
        await waitUntil { files.listings["Sources"] == .loaded([Self.file("a.swift"), Self.file("b.swift")]) }
        // `docs` was never loaded: not listed.
        #expect(Array(source.listCalls.dropFirst(before)) == ["Sources"])
        #expect(changes.items.last == FilesSession.Change(relisted: ["Sources"], vanished: []))
        #expect(files.listings["docs"] == nil)
        feed.finish()
        await files.stop()
    }

    @Test func aFolderMissingFromItsParentsNewListingDropsWithItsLoadedChildren() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("Sources")], "Sources": [Self.dir("Deep")], "Sources/Deep": [Self.file("x")]])
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let files = make(source)
        let changes = Log<FilesSession.Change>()
        _ = files.observe { changes.record($0) }
        files.start()
        await waitUntil { files.listings[""] != nil }
        await files.load("Sources")
        await files.load("Sources/Deep")

        source.setTree(["": []])
        let before = source.listCalls.count
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["", "Sources", "Sources/Deep"]))
        await waitUntil { files.listings["Sources"] == nil }
        #expect(files.listings["Sources/Deep"] == nil)
        #expect(files.listings[""] == .loaded([]))
        #expect(changes.items.last == FilesSession.Change(relisted: [""], vanished: ["Sources"]))
        // Parents first: the folders found gone in the root's listing are not listed themselves.
        #expect(Array(source.listCalls.dropFirst(before)) == [""])
        feed.finish()
        await files.stop()
    }

    @Test func aFolderWhoseReListIsNotFoundDropsWithItsDescendants() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("Sources")], "Sources": [Self.dir("Deep")], "Sources/Deep": [Self.file("x")]])
        let (files, feed) = await started(source)
        let changes = Log<FilesSession.Change>()
        _ = files.observe { changes.record($0) }
        await files.load("Sources")
        await files.load("Sources/Deep")

        // Only `Sources` is named (its parent wasn't re-listed): its own listing answers `notFound`.
        source.setTree(["": [Self.dir("Sources")]])
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["Sources"]))
        await waitUntil { files.listings["Sources"] == nil }
        #expect(files.listings["Sources/Deep"] == nil)
        #expect(files.listings[""] != nil)
        #expect(changes.items.last == FilesSession.Change(relisted: [], vanished: ["Sources"]))
        feed.finish()
        await files.stop()
    }

    @Test func overflowReListsEveryLoadedFolder() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a"), Self.dir("b")], "a": [], "b": []])
        let (files, feed) = await started(source)
        await files.load("a")
        let before = source.listCalls.count
        feed.yield(FilesChanged(sessionID: Self.session, dirs: [], overflow: true))
        await waitUntil { source.listCalls.count == before + 2 }
        #expect(source.listCalls.count == before + 2)
        #expect(Set(source.listCalls.dropFirst(before)) == ["", "a"])
        feed.finish()
        await files.stop()
    }

    @Test func aFailedReListKeepsTheOldListingAndMarksItUntilOneSucceeds() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("x")]])
        let (files, feed) = await started(source)
        await files.load("a")

        source.failList("a", with: ProtocolError(code: .internalError, message: "Reading the workspace took too long. Try again."))
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        await waitUntil { files.refreshFailures["a"] != nil }
        #expect(files.listings["a"] == .loaded([Self.file("x")]))
        #expect(files.refreshFailures["a"] == FilesSession.Failure(code: .internalError, message: "Reading the workspace took too long. Try again."))

        // `invalidRequest` (an archive racing the batch, or a folder turned file) is not a vanish either.
        source.failList("a", with: ProtocolError(code: .invalidRequest, message: "archived"))
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        await waitUntil { files.refreshFailures["a"]?.code == .invalidRequest }
        #expect(files.listings["a"] == .loaded([Self.file("x")]))

        source.failList("a", with: nil)
        source.setTree(["": [Self.dir("a")], "a": [Self.file("y")]])
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        await waitUntil { files.refreshFailures["a"] == nil }
        #expect(files.listings["a"] == .loaded([Self.file("y")]))
        feed.finish()
        await files.stop()
    }

    @Test func aLostConnectionResubscribesAndReListsWhatWasLoaded() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": []])
        let (first, firstFeed) = AsyncStream.makeStream(of: FilesChanged.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(first))
        source.enqueue(.networkFailure)
        source.enqueue(.stream(second))
        let files = make(source)
        files.start()
        await waitUntil { files.listings[""] != nil }
        await files.load("a")
        let before = source.listCalls.count
        firstFeed.finish()
        await waitUntil { source.listCalls.count >= before + 2 }
        #expect(Set(source.listCalls.dropFirst(before)) == ["", "a"])
        #expect(source.followCalls == 3)
        #expect(files.phase == .live)
        // The new stream is the one followed.
        source.setTree(["": [Self.dir("a")], "a": [Self.file("new")]])
        secondFeed.yield(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        await waitUntil { files.listings["a"] == .loaded([Self.file("new")]) }
        #expect(files.listings["a"] == .loaded([Self.file("new")]))
        secondFeed.finish()
        await files.stop()
    }

    @Test func anEndedStreamWhoseResubscribeIsRefusedIsUnavailableWithNoTree() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("x")]])
        let (files, feed) = await started(source)
        await files.load("a")
        source.failList("a", with: ProtocolError(code: .internalError, message: "slow"))
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        await waitUntil { files.refreshFailures["a"] != nil }
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "main is archived")))
        feed.finish()
        await waitUntil { files.phase == .unavailable("main is archived") }
        #expect(files.phase == .unavailable("main is archived"))
        #expect(files.listings.isEmpty)
        #expect(files.refreshFailures.isEmpty)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.followCalls == 2)
        await files.stop()
    }

    @Test func streamsAcceptedThenEndedWithNothingBackOffFurtherAfterThreeInARow() async {
        let source = FakeFilesSource()
        source.setTree(["": []])
        for _ in 0 ..< 4 {
            let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
            feed.finish()
            source.enqueue(.stream(events))
        }
        // A stream that delivers a batch resets the backoff.
        let (live, liveFeed) = AsyncStream.makeStream(of: FilesChanged.self)
        liveFeed.yield(FilesChanged(sessionID: Self.session, dirs: [""]))
        liveFeed.finish()
        source.enqueue(.stream(live))
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "gone")))
        let log = DelayLog()
        let files = FilesSession(session: Self.session, source: { source }, backoff: .standard, sleep: { try await log.sleep($0) })
        files.start()
        await waitUntil { files.phase == .unavailable("gone") }
        #expect(log.delays == [.milliseconds(500), .milliseconds(500), .milliseconds(500), .seconds(1), .milliseconds(500)])
        await files.stop()
    }

    @Test func aDisconnectMidReListIsNoFolderFailure() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("x")]])
        let (files, feed) = await started(source)
        await files.load("a")
        let (second, secondFeed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(second))
        source.failList("", with: ClientError.connectionClosed)
        source.failList("a", with: ClientError.connectionClosed)
        let before = source.listCalls.count
        feed.yield(FilesChanged(sessionID: Self.session, dirs: [], overflow: true))
        await waitUntil { source.listCalls.count > before }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(files.refreshFailures.isEmpty)
        #expect(files.listings[""] == .loaded([Self.dir("a")]))
        #expect(files.listings["a"] == .loaded([Self.file("x")]))
        // The rest of the pass is skipped: the connection is gone.
        #expect(source.listCalls.count == before + 1)

        // The resubscribe re-lists everything.
        source.failList("", with: nil)
        source.failList("a", with: nil)
        source.setTree(["": [Self.dir("a")], "a": [Self.file("y")]])
        feed.finish()
        await waitUntil { files.listings["a"] == .loaded([Self.file("y")]) }
        #expect(files.listings["a"] == .loaded([Self.file("y")]))
        secondFeed.finish()
        await files.stop()
    }

    @Test func aFirstListingCutByADisconnectIsListedOnResubscribe() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("b")], "b": [Self.file("x")]])
        source.failList("", with: ClientError.connectionClosed)
        source.failList("b", with: ClientError.connectionClosed)
        let (first, firstFeed) = AsyncStream.makeStream(of: FilesChanged.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let files = make(source)
        files.start()
        await waitUntil { !source.listCalls.isEmpty }
        await files.load("b")
        // Neither the root nor `b` is a failed folder.
        #expect(files.listings.isEmpty)
        source.failList("", with: nil)
        source.failList("b", with: nil)
        firstFeed.finish()
        await waitUntil { files.listings["b"] != nil }
        #expect(files.listings[""] == .loaded([Self.dir("b")]))
        #expect(files.listings["b"] == .loaded([Self.file("x")]))
        secondFeed.finish()
        await files.stop()
    }

    @Test func aLoadWithNoConnectionIsListedOnceConnected() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("x")]])
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let link = Link()
        let files = FilesSession(
            session: Self.session, source: { link.connected ? source : nil }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }
        )
        files.start()
        await files.load("a")
        #expect(source.listCalls.isEmpty)
        link.connected = true
        await waitUntil { files.listings["a"] != nil }
        #expect(files.listings["a"] == .loaded([Self.file("x")]))
        #expect(Set(source.listCalls) == ["", "a"])
        feed.finish()
        await files.stop()
    }

    @Test func aParentReListVanishesAChildWhoseFirstLoadIsInFlight() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("x")]])
        let (files, feed) = await started(source)
        let changes = Log<FilesSession.Change>()
        _ = files.observe { changes.record($0) }
        source.holdList("a")
        let loading = Task { await files.load("a") }
        await waitUntil { source.isListHeld }
        source.setTree(["": []])
        feed.yield(FilesChanged(sessionID: Self.session, dirs: [""]))
        await waitUntil { files.listings[""] == .loaded([]) }
        #expect(changes.items.last == FilesSession.Change(relisted: [""], vanished: ["a"]))
        source.releaseList("a")
        await loading.value
        // The held answer (the old tree) is dropped: the folder is gone.
        #expect(files.listings["a"] == nil)
        feed.finish()
        await files.stop()
    }

    @Test func overflowReListsAFolderStillLoading() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("old")]])
        let (files, feed) = await started(source)
        source.holdList("a")
        let loading = Task { await files.load("a") }
        await waitUntil { source.isListHeld }
        source.setTree(["": [Self.dir("a")], "a": [Self.file("new")]])
        feed.yield(FilesChanged(sessionID: Self.session, dirs: [], overflow: true))
        await waitUntil { files.listings["a"] == .loaded([Self.file("new")]) }
        source.releaseList("a")
        await loading.value
        #expect(files.listings["a"] == .loaded([Self.file("new")]))
        #expect(source.listCalls.filter { $0 == "a" }.count == 2)
        feed.finish()
        await files.stop()
    }

    @Test func anArchivedOrUnknownSessionIsUnavailableWithoutRetrying() async {
        let source = FakeFilesSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "No such session")))
        let files = make(source)
        files.start()
        await waitUntil { files.phase != .loading }
        #expect(files.phase == .unavailable("No such session"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.followCalls == 1)
        #expect(source.listCalls.isEmpty)
        await files.stop()
    }

    @Test func aFailedFolderKeepsItsErrorAndLoadRetriesIt() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("locked")], "locked": [Self.file("x")]])
        source.failList("locked", with: ProtocolError(code: .permissionDenied, message: "no"))
        let (files, feed) = await started(source)
        await files.load("locked")
        #expect(files.listings["locked"] == .failed(code: .permissionDenied, message: "no"))
        source.failList("locked", with: nil)
        await files.load("locked")
        #expect(files.listings["locked"] == .loaded([Self.file("x")]))
        // Loaded: a further load lists nothing.
        let before = source.listCalls.count
        await files.load("locked")
        #expect(source.listCalls.count == before)
        feed.finish()
        await files.stop()
    }

    @Test func loadingAFolderThatIsGoneReportsItVanished() async {
        let source = FakeFilesSource()
        source.setTree(["": []])
        let (files, feed) = await started(source)
        let changes = Log<FilesSession.Change>()
        let token = files.observe { changes.record($0) }
        await files.load("gone")
        #expect(files.listings["gone"] == nil)
        #expect(changes.items.last?.vanished == ["gone"])
        files.unobserve(token)
        await files.load("gone")
        #expect(changes.items.count == 1)
        feed.finish()
        await files.stop()
    }

    @Test func aBatchArrivingMidListingWinsOverTheStaleAnswer() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("old")]])
        let (files, feed) = await started(source)
        source.holdList("a")
        let loading = Task { await files.load("a") }
        await waitUntil { source.isListHeld }

        // The held listing answers with the old tree; the batch's re-list (of a folder still loading) sees the new one.
        source.setTree(["": [Self.dir("a")], "a": [Self.file("new")]])
        feed.yield(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        await waitUntil { files.listings["a"] == .loaded([Self.file("new")]) }
        source.releaseList("a")
        await loading.value
        #expect(files.listings["a"] == .loaded([Self.file("new")]))
        feed.finish()
        await files.stop()
    }

    @Test func aListingAnsweredAfterStopIsDropped() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("a")], "a": [Self.file("x")]])
        let (files, feed) = await started(source)
        source.holdList("a")
        let loading = Task { await files.load("a") }
        await waitUntil { source.isListHeld }
        feed.finish()
        await files.stop()
        source.releaseList("a")
        await loading.value
        #expect(files.listings.isEmpty)
    }

    @Test func readAndSearchGoToTheSource() async throws {
        let source = FakeFilesSource()
        source.setTree(["": []])
        source.setContent(.text("hi", truncated: false, size: 2), for: "a.txt")
        source.setSearchResult(FileSearchResult(paths: ["a.txt"], truncated: true))
        let (files, feed) = await started(source)
        #expect(try await files.read("a.txt") == .text("hi", truncated: false, size: 2))
        #expect(try await files.search("a") == FileSearchResult(paths: ["a.txt"], truncated: true))
        await #expect(throws: ProtocolError.self) { _ = try await files.read("missing") }
        #expect(source.readCalls == ["a.txt", "missing"])
        #expect(source.searchCalls == ["a"])
        feed.finish()
        await files.stop()
    }

    @Test func twoWindowsShareOneSessionAndOnlyTheLastReleaseUnsubscribes() async {
        let source = FakeFilesSource()
        source.setTree(["": []])
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let registry = FilesSessionRegistry { FilesSession(session: $0, source: { source }) }
        let first = registry.acquire(Self.session)
        let second = registry.acquire(Self.session)
        #expect(first === second)
        await waitUntil { first.listings[""] != nil }
        #expect(source.followCalls == 1)
        registry.release(Self.session)
        await registry.settle()
        #expect(source.unsubscribes == 0)
        #expect(first.phase == .live)
        registry.release(Self.session)
        feed.finish()
        await registry.settle()
        #expect(source.unsubscribes == 1)
        #expect(registry.existing(Self.session) == nil)
    }

    @Test func pathHelpers() {
        #expect(FilesSession.parent(of: "a/b/c.swift") == "a/b")
        #expect(FilesSession.parent(of: "c.swift") == "")
        #expect(FilesSession.name(of: "a/b/c.swift") == "c.swift")
        #expect(FilesSession.name(of: "c.swift") == "c.swift")
    }

    @Test func aTruncatedListingIsFlaggedUntilAListingSaysOtherwiseAndGoesWithItsFolder() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.dir("big")], "big": [Self.file("a")]], truncated: ["", "big"])
        let (files, feed) = await started(source)
        await files.load("big")
        #expect(files.truncated == ["", "big"])
        // The next listing of the root isn't truncated; `big` is gone from it.
        source.setTree(["": [Self.file("x")]])
        feed.yield(FilesChanged(sessionID: Self.session, dirs: [""]))
        await waitUntil { files.listings["big"] == nil }
        #expect(files.truncated.isEmpty)
        feed.finish()
        await files.stop()
        #expect(files.truncated.isEmpty)
    }

    @Test func anUnavailableSessionFollowsAgainWhenToldItMayShowAgain() async {
        let source = FakeFilesSource()
        source.setTree(["": [Self.file("README.md")]])
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "archived")))
        let files = make(source)
        // Before it runs at all: nothing to retry.
        files.retryIfUnavailable()
        #expect(source.followCalls == 0)
        files.start()
        await waitUntil { files.phase == .unavailable("archived") }
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        files.retryIfUnavailable()
        #expect(files.phase == .loading)
        await waitUntil { files.listings[""] != nil }
        #expect(files.phase == .live)
        #expect(files.listings[""] == .loaded([Self.file("README.md")]))
        #expect(source.followCalls == 2)
        // Live: a second call changes nothing.
        files.retryIfUnavailable()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.followCalls == 2)
        feed.finish()
        await files.stop()
        #expect(source.unsubscribes == 1)
    }

    @Test func aStoppedUnavailableSessionIsNotRevived() async {
        let source = FakeFilesSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "gone")))
        let files = make(source)
        files.start()
        await waitUntil { files.phase == .unavailable("gone") }
        await files.stop()
        files.retryIfUnavailable()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.followCalls == 1)
    }
}

/// Whether the fake connection is up (a session's `source` closure reads it).
@MainActor
private final class Link {
    var connected = false
}
