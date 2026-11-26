import Foundation
import Synchronization
import Testing
import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TempDirTests {
    /// The path is gone when `remove` returns; the contents are deleted off the caller's thread, and nothing is left.
    @Test func removeFreesThePathAtOnceAndDeletesEverythingLater() async throws {
        let temp = try TempDir()
        try FileManager.default.createDirectory(at: temp.url.appending(path: "a/b"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: temp.url.appending(path: "a/b/file"))
        let doomed = temp.remove()
        #expect(doomed != temp.url, "moved aside")
        #expect(!FileManager.default.fileExists(atPath: temp.url.path))
        await TempDirTrash.shared.waitUntilDeleted(doomed)
        #expect(!FileManager.default.fileExists(atPath: doomed.path))
    }

    /// A directory already gone (removed twice, or by the test itself) is no error.
    @Test func removingAMissingDirectoryIsHarmless() async throws {
        let temp = try TempDir()
        let doomed = temp.remove()
        #expect(temp.remove() == temp.url, "nothing to move aside")
        await TempDirTrash.shared.waitUntilDeleted(doomed)
        await TempDirTrash.shared.waitUntilDeleted(temp.url)  // never queued: returns at once
        #expect(!FileManager.default.fileExists(atPath: temp.url.path))
        #expect(!FileManager.default.fileExists(atPath: doomed.path))
    }

    /// A waiter's own directory goes next, ahead of the backlog the whole run has queued (#663): mid-run that backlog is
    /// every finished test's scratch dirs, and waiting it out took over a minute.
    @Test func aWaitedForDirectoryJumpsTheBacklog() async throws {
        let gate = RemovalGate()
        let trash = TempDirTrash { gate.remove($0) }
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b"), c = URL(fileURLWithPath: "/c")
        trash.enqueue(a)
        #expect(await waitFor { gate.entered == [a] })
        trash.enqueue(c)
        trash.enqueue(b)
        async let waited: Void = trash.waitUntilDeleted(b)
        #expect(await waitFor { trash.waiterCount == 1 })
        gate.release()
        await waited
        #expect(Array(gate.removed.prefix(2)) == [a, b])
    }

    /// A cancelled wait returns at once, though the worker is stuck elsewhere (AGENTS.md: cancellable waits).
    @Test func aCancelledWaitReturnsWhileTheWorkerIsStuck() async throws {
        let gate = RemovalGate()
        let trash = TempDirTrash { gate.remove($0) }
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        trash.enqueue(a)
        #expect(await waitFor { gate.entered == [a] })
        trash.enqueue(b)
        let wait = Task { await trash.waitUntilDeleted(b) }
        #expect(await waitFor { trash.waiterCount == 1 })
        wait.cancel()
        #expect(await untilCancelled(wait) != nil, "the cancelled wait ended")
        #expect(gate.removed.isEmpty, "a is still stuck, b still queued")
        #expect(trash.waiterCount == 0)
        gate.release()
    }

    /// A wait that is cancelled before it starts never registers.
    @Test func aWaitCancelledBeforeItStartsReturnsAtOnce() async throws {
        let gate = RemovalGate()
        let trash = TempDirTrash { gate.remove($0) }
        let a = URL(fileURLWithPath: "/a")
        trash.enqueue(a)
        #expect(await waitFor { gate.entered == [a] })
        let wait = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await trash.waitUntilDeleted(a)
        }
        #expect(await untilCancelled(wait) != nil)
        #expect(trash.waiterCount == 0)
        gate.release()
    }

    /// Every scratch directory lives under the run's root, never loose in `/tmp` (#607).
    @Test func scratchDirectoriesLiveUnderTheTestRoot() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(temp.url.deletingLastPathComponent().path == TestRoot.url.canonicalized.path)
    }

    /// Outside `scripts/test.sh` each process gets `pct-<pid>`; roots of dead processes (a crash skips the at-exit
    /// removal) are swept, live ones and unrelated names stay (#607).
    @Test func theFallbackRootIsPerProcessAndSweepsDeadSiblings() async throws {
        let parent = try TempDir()
        defer { parent.remove() }
        let names = ["pct-111", "pct-222", "pct-abc", "percolator-0a1b2c3d"]
        for name in names {
            try FileManager.default.createDirectory(at: parent.url.appending(path: "\(name)/x"), withIntermediateDirectories: true)
        }
        let root = try TestRoot.fallback(in: parent.url, pid: 333) { $0 == 222 }
        #expect(root == parent.url.appending(path: "pct-333", directoryHint: .isDirectory))
        #expect(FileManager.default.fileExists(atPath: root.path))
        let left = try FileManager.default.contentsOfDirectory(atPath: parent.url.path).filter { !$0.hasPrefix(".trash-") }.sorted()
        #expect(left == ["pct-222", "pct-333", "pct-abc", "percolator-0a1b2c3d"])
    }

    /// No Core test makes loose `/tmp/percolator-*` directories: they outlive the run (#607). Use `TempDir`.
    @Test func noTestWritesLooseTmpDirectories() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let needle = "\"/tmp/" + "percolator-"
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.contains(needle) {
                offenders.append("\(file.lastPathComponent):\(number + 1)")
            }
        }
        #expect(offenders.isEmpty, "use TempDir: \(offenders)")
    }
}

/// Holds the trash worker's first removal until released; records every removal.
private final class RemovalGate: Sendable {
    private let state = Mutex<(entered: [URL], removed: [URL])>(([], []))
    private let held = DispatchSemaphore(value: 0)

    var entered: [URL] { state.withLock { $0.entered } }
    var removed: [URL] { state.withLock { $0.removed } }

    /// Runs on the trash's own thread, so blocking it is what a slow delete does.
    func remove(_ url: URL) {
        let first = state.withLock { state in
            state.entered.append(url)
            return state.entered.count == 1
        }
        if first { held.wait() }
        state.withLock { $0.removed.append(url) }
    }

    func release() { held.signal() }
}
