import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite struct FileWatcherTests {
    @Test func gitInternalsAreIgnoredExceptTheOnesThatMoveTheDiff() {
        #expect(FSEventsWatcher.isRelevant("/w/Sources/A.swift"))
        #expect(FSEventsWatcher.isRelevant("/w/.git/HEAD"))
        #expect(FSEventsWatcher.isRelevant("/w/.git/index"))
        #expect(FSEventsWatcher.isRelevant("/w/.git/refs/heads/main"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git/objects/ab/cdef"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git/index.lock"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git/logs/HEAD"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git"))
    }

    @Test func gitDirsOutsideTheRootCountForHeadIndexAndRefs() {
        let dirs = ["/repo/.git/worktrees/w"]
        #expect(FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/HEAD", gitDirs: dirs))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/index", gitDirs: dirs))
        #expect(!FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/index.lock", gitDirs: dirs))
        #expect(!FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/logs/HEAD", gitDirs: dirs))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/refs/heads/main", gitDirs: ["/repo/.git"]))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/packed-refs", gitDirs: ["/repo/.git"]))
    }

    @Test func aWorktreeIgnoresTheSharedDirectorysHeadAndIndexButKeepsItsRefs() {
        let own = ["/repo/.git/worktrees/w"], shared = ["/repo/.git"]
        func relevant(_ path: String) -> Bool { FSEventsWatcher.isRelevant(path, gitDirs: own, sharedGitDirs: shared) }
        // The worktree's own directory (inside the shared one) is judged first.
        #expect(relevant("/repo/.git/worktrees/w/HEAD"))
        #expect(relevant("/repo/.git/worktrees/w/index"))
        #expect(!relevant("/repo/.git/worktrees/w/index.lock"))
        // The main checkout's and other worktrees' writes are noise.
        #expect(!relevant("/repo/.git/HEAD"))
        #expect(!relevant("/repo/.git/index"))
        #expect(!relevant("/repo/.git/worktrees/other/HEAD"))
        #expect(!relevant("/repo/.git/worktrees/other/index"))
        #expect(!relevant("/repo/.git/objects/ab/cdef"))
        // Branch moves (a base branch, a commit elsewhere) still refresh.
        #expect(relevant("/repo/.git/refs/heads/main"))
        #expect(relevant("/repo/.git/packed-refs"))
        // Paths under the root are unaffected.
        #expect(relevant("/wt/Sources/A.swift"))
        // Without shared directories nothing changes: the git dir keeps HEAD, index and refs.
        #expect(FSEventsWatcher.isRelevant("/repo/.git/HEAD", gitDirs: ["/repo/.git"]))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/index", gitDirs: ["/repo/.git"]))
    }

    @Test(.timeLimit(.minutes(3)))
    func aLinkedWorktreeIgnoresTheSharedDirectorysIndexButHearsItsOwnIndexAndSharedRefs() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        let own = temp.url.appending(path: "own", directoryHint: .isDirectory)
        let common = temp.url.appending(path: "common", directoryHint: .isDirectory)
        for dir in [root, own, common, common.appending(path: "refs/heads", directoryHint: .isDirectory)] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let changes = ChangeCounter()
        let handle = FSEventsWatching(latency: 0.05).watch(root, gitDirs: [own], sharedGitDirs: [common]) { changes.record() }
        defer { handle.stop() }
        // Prime: the stream starts asynchronously, so keep touching the worktree's own HEAD until it fires.
        #expect(try await changes.rewrite(own.appending(path: "HEAD"), untilPast: 0))
        let baseline = try await changes.settled() // late events for the directories and priming writes above

        // Negative first: the shared directory's index is another worktree's business.
        try "x".write(to: common.appending(path: "index"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(changes.count == baseline)

        #expect(try await changes.rewrite(own.appending(path: "index"), untilPast: baseline))
        let settled = try await changes.settled()
        #expect(try await changes.rewrite(common.appending(path: "refs/heads/x"), untilPast: settled))
    }

    @Test(.timeLimit(.minutes(2)))
    func reportsAFileCreatedUnderTheRootAndStopsAfterStop() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let changes = ChangeCounter()
        let handle = FSEventsWatching(latency: 0.05).watch(temp.url, gitDirs: []) { changes.record() }
        #expect(try await changes.rewrite(temp.url.appending(path: "a.txt"), untilPast: 0))

        handle.stop() // waits out a callback still running on the watcher's queue, so the count is final
        let settled = changes.count
        try "y".write(to: temp.url.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(600))
        #expect(changes.count == settled)
    }
}

/// Counts a watcher's callbacks and waits on them by condition, never by a fixed pause (#188): the stream starts
/// asynchronously and reports only changes made once it runs (`SinceNow`), and when the machine is busy (the full package
/// lane, whose git fixtures write thousands of files, beside a UI-test VM) FSEvents delivers many seconds late or
/// coalesces a single write away.
private final class ChangeCounter: Sendable {
    private let changes = Atomic<Int>(0)

    var count: Int { changes.load(ordering: .relaxed) }

    func record() { changes.add(1, ordering: .relaxed) }

    /// Rewrites `url` until a change past `previous` is reported, or `limit` passes; true when one was.
    func rewrite(_ url: URL, untilPast previous: Int, limit: Duration = .seconds(60)) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        var attempt = 0
        while count <= previous, ContinuousClock.now < deadline {
            try "w\(attempt)".write(to: url, atomically: true, encoding: .utf8)
            attempt += 1
            try await Task.sleep(for: .milliseconds(200))
        }
        return count > previous
    }

    /// The count once no change has arrived for `quiet` (late events for earlier writes), waiting at most `limit`.
    func settled(quiet: Duration = .seconds(2), limit: Duration = .seconds(30)) async throws -> Int {
        let deadline = ContinuousClock.now + limit
        var last = count
        repeat {
            try await Task.sleep(for: quiet)
            let now = count
            if now == last { return now }
            last = now
        } while ContinuousClock.now < deadline
        return last
    }
}
