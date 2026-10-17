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
