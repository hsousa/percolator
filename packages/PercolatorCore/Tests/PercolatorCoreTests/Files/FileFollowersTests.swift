import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `files.watch`'s per-file follow (#474): one watch per file, a change is judged by the file's stamp after a coalesce.
@Suite(.timeLimit(.minutes(1))) struct FileFollowersTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let other = SessionID(host: HostID(rawValue: "h"), local: "o")

    struct Rig {
        let temp: TempDir
        let watching = FakeWatching()
        let clock = ManualClock()
        let followers: FileFollowers
        let file: URL

        init() throws {
            temp = try TempDir()
            followers = FileFollowers(watching: watching, clock: clock, coalesce: .milliseconds(200), pollInterval: .seconds(10))
            file = temp.url.canonicalized.appending(path: "spec.md")
            try Data("a".utf8).write(to: file)
        }

        /// Fires the fake watch and lets the coalesce window pass.
        func settle() async {
            watching.fire([file.path])
            await clock.waitForSleepers(1)
            clock.advance(by: .milliseconds(200))
            _ = await pollUntil { await !followers.isChecking }
        }
    }

    @Test func aChangeDeleteAndRecreateAreReportedInOrder() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        var events = await rig.followers.follow(rig.file, session: Self.session).makeAsyncIterator()

        try Data("ab".utf8).write(to: rig.file)
        await rig.settle()
        #expect(await events.next() == .modified)

        try FileManager.default.removeItem(at: rig.file)
        await rig.settle()
        #expect(await events.next() == .deleted)

        try Data("c".utf8).write(to: rig.file)
        await rig.settle()
        #expect(await events.next() == .created)
    }

    /// #476: `FileService.readable` can hand a resolved file URL with a directory hint (`spec.md/`); FSEvents reports the plain
    /// path, so the follow must match it anyway.
    @Test func aFileURLWithATrailingSlashStillMatchesItsEvents() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hinted = URL(filePath: rig.file.path(percentEncoded: false), directoryHint: .isDirectory)
        #expect(hinted.path(percentEncoded: false).hasSuffix("/"))
        var events = await rig.followers.follow(hinted, session: Self.session).makeAsyncIterator()
        try Data("ab".utf8).write(to: rig.file)
        await rig.settle()
        #expect(await events.next() == .modified)
    }

    @Test func anAtomicRenameOverOfTheSameSizeIsAModification() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        var events = await rig.followers.follow(rig.file, session: Self.session).makeAsyncIterator()
        let replacement = rig.temp.url.appending(path: ".spec.tmp")
        try Data("z".utf8).write(to: replacement)
        #expect(rename(replacement.path, rig.file.path) == 0)
        await rig.settle()
        #expect(await events.next() == .modified)
    }

    @Test func aWatchEventWithNoChangeToTheFileSendsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        var events = await rig.followers.follow(rig.file, session: Self.session).makeAsyncIterator()
        await rig.settle()
        try Data("ab".utf8).write(to: rig.file)
        await rig.settle()
        // The first (unchanged) event yielded nothing: the next one is the modification.
        #expect(await events.next() == .modified)
    }

    @Test func twoFollowersShareOneWatchWhichStopsAfterTheLast() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let first = await rig.followers.follow(rig.file, session: Self.session)
        var second = await rig.followers.follow(rig.file, session: Self.session).makeAsyncIterator()
        #expect(rig.watching.started == 1)
        #expect(await rig.followers.followedCount == 1)

        try Data("ab".utf8).write(to: rig.file)
        await rig.settle()
        #expect(await second.next() == .modified)
        var firstIterator = first.makeAsyncIterator()
        #expect(await firstIterator.next() == .modified)

        await rig.followers.end(session: Self.session)
        #expect(await second.next() == nil)
        #expect(await firstIterator.next() == nil)
        #expect(rig.watching.stopped == 1)
        #expect(await rig.followers.followedCount == 0)
    }

    @Test func aFollowerGoingAwayReleasesTheWatch() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        do {
            let events = await rig.followers.follow(rig.file, session: Self.session)
            let task = Task { for await _ in events {} }
            task.cancel()
            await task.value
        }
        #expect(await pollUntil { await rig.followers.followedCount == 0 })
        #expect(rig.watching.stopped == 1)
    }

    @Test func endingASessionLeavesOtherSessionsFollowers() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // Held: a dropped stream's release races the second follow and, winning under load, stops the shared watch (#599).
        let ended = await rig.followers.follow(rig.file, session: Self.session)
        var kept = await rig.followers.follow(rig.file, session: Self.other).makeAsyncIterator()
        await rig.followers.end(session: Self.session)
        withExtendedLifetime(ended) {}
        #expect(rig.watching.stopped == 0)
        try Data("ab".utf8).write(to: rig.file)
        await rig.settle()
        #expect(await kept.next() == .modified)
        #expect(await rig.followers.sessions() == [Self.other])
    }

    @Test func aRefusedWatchPolls() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock()
        let followers = FileFollowers(watching: RefusingWatching(), clock: clock, coalesce: .milliseconds(200), pollInterval: .seconds(10))
        let file = temp.url.canonicalized.appending(path: "a.txt")
        try Data("a".utf8).write(to: file)
        var events = await followers.follow(file, session: Self.session).makeAsyncIterator()
        try Data("ab".utf8).write(to: file)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(10))
        await clock.waitForSleepers(2)
        clock.advance(by: .milliseconds(200))
        #expect(await events.next() == .modified)
    }

    @Test func shutdownEndsEveryFollowerAndRefusesNewOnes() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        var events = await rig.followers.follow(rig.file, session: Self.session).makeAsyncIterator()
        await rig.followers.shutdown()
        #expect(await events.next() == nil)
        var late = await rig.followers.follow(rig.file, session: Self.session).makeAsyncIterator()
        #expect(await late.next() == nil)
        #expect(await rig.followers.followedCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRealWatcherReportsAWrite() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let followers = FileFollowers(coalesce: .milliseconds(50))
        let file = temp.url.canonicalized.appending(path: "a.txt")
        try Data("a".utf8).write(to: file)
        var events = await followers.follow(file, session: Self.session).makeAsyncIterator()
        // FSEvents may start after the first write: keep writing until a change arrives.
        let writer = Task {
            var count = 0
            while !Task.isCancelled {
                count += 1
                try? Data(String(repeating: "b", count: count).utf8).write(to: file)
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
        defer { writer.cancel() }
        #expect(await events.next() == .modified)
        await followers.shutdown()
    }
}
