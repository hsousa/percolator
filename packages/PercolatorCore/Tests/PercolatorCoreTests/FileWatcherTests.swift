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

    @Test(.timeLimit(.minutes(1)))
    func aLinkedWorktreeIgnoresTheSharedDirectorysIndexButHearsItsOwnIndexAndSharedRefs() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        let own = temp.url.appending(path: "own", directoryHint: .isDirectory)
        let common = temp.url.appending(path: "common", directoryHint: .isDirectory)
        for dir in [root, own, common, common.appending(path: "refs/heads", directoryHint: .isDirectory)] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let count = Atomic<Int>(0)
        let handle = FSEventsWatching(latency: 0.05).watch(root, gitDirs: [own], sharedGitDirs: [common]) { count.add(1, ordering: .relaxed) }
        defer { handle.stop() }
        // Prime: under load the stream can take seconds to start, so keep touching the worktree's own HEAD until it fires.
        for attempt in 0 ..< 200 where count.load(ordering: .relaxed) == 0 {
            try "p\(attempt)".write(to: own.appending(path: "HEAD"), atomically: true, encoding: .utf8)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(count.load(ordering: .relaxed) > 0)
        try await Task.sleep(for: .milliseconds(1000)) // late events for the directories and priming writes above
        let baseline = count.load(ordering: .relaxed)

        // Negative first: the shared directory's index is another worktree's business.
        try "x".write(to: common.appending(path: "index"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(count.load(ordering: .relaxed) == baseline)

        // Positive checks rewrite until they fire: under load FSEvents can drop or delay a single write.
        func fires(writing url: URL, after previous: Int) async throws -> Bool {
            for attempt in 0 ..< 100 where count.load(ordering: .relaxed) == previous {
                try "y\(attempt)".write(to: url, atomically: true, encoding: .utf8)
                try await Task.sleep(for: .milliseconds(100))
            }
            return count.load(ordering: .relaxed) > previous
        }
        #expect(try await fires(writing: own.appending(path: "index"), after: baseline))

        try await Task.sleep(for: .milliseconds(800)) // let late events for the index write settle
        let settled = count.load(ordering: .relaxed)
        #expect(try await fires(writing: common.appending(path: "refs/heads/x"), after: settled))
    }

    @Test(.timeLimit(.minutes(1)))
    func reportsAFileCreatedUnderTheRootAndStopsAfterStop() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let count = Atomic<Int>(0)
        let handle = FSEventsWatching(latency: 0.05).watch(temp.url, gitDirs: []) { count.add(1, ordering: .relaxed) }
        try await Task.sleep(for: .milliseconds(300)) // let the stream start before the change
        try "x".write(to: temp.url.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        for _ in 0 ..< 200 where count.load(ordering: .relaxed) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(count.load(ordering: .relaxed) > 0)

        handle.stop()
        try await Task.sleep(for: .milliseconds(300))
        let settled = count.load(ordering: .relaxed)
        try "y".write(to: temp.url.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(600))
        #expect(count.load(ordering: .relaxed) == settled)
    }
}
