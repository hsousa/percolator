import CoreServices
import Foundation
import os

/// Stops a running watch. Safe to call more than once.
protocol FileWatchHandle: Sendable {
    func stop()
}

/// Reports that something under a folder changed. Coalesced by the system, not per file: callers recompute and compare.
/// `gitDirs` are git directories outside `root` (a linked worktree's `.git` is a file; its HEAD and index live elsewhere).
protocol FileWatching: Sendable {
    func watch(_ root: URL, gitDirs: [URL], onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle
}

struct FSEventsWatching: FileWatching {
    var latency: TimeInterval

    init(latency: TimeInterval = 0.1) {
        self.latency = latency
    }

    func watch(_ root: URL, gitDirs: [URL], onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
        FSEventsWatcher(root: root, gitDirs: gitDirs, latency: latency, onChange: onChange)
    }
}

/// An FSEvents stream over a folder, delivering on its own serial queue.
final class FSEventsWatcher: FileWatchHandle, @unchecked Sendable {
    private final class Box {
        let onChange: @Sendable () -> Void
        let gitDirs: [String]
        init(gitDirs: [String], _ onChange: @escaping @Sendable () -> Void) {
            self.gitDirs = gitDirs
            self.onChange = onChange
        }
    }

    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "percolator.file-watcher")

    init(root: URL, gitDirs: [URL] = [], latency: TimeInterval, onChange: @escaping @Sendable () -> Void) {
        let gitPaths = gitDirs.map { $0.canonicalized.path }
        let box = Box(gitDirs: gitPaths, onChange)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if changed.prefix(count).contains(where: { FSEventsWatcher.isRelevant($0, gitDirs: box.gitDirs) }) { box.onChange() }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
        )
        guard let created = FSEventStreamCreate(
            nil, callback, &context, ([root.path] + gitPaths) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else {
            Unmanaged.passUnretained(box).release() // balances passRetained: no stream owns the context
            Logger(subsystem: "dev.percolator.daemon", category: "diff").error("Couldn't watch \(root.path, privacy: .public)")
            return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        stream = created
    }

    func stop() {
        let stopping = lock.withLock { () -> FSEventStreamRef? in
            defer { stream = nil }
            return stream
        }
        guard let stopping else { return }
        FSEventStreamStop(stopping)
        FSEventStreamInvalidate(stopping)
        // Release (which frees the callback's context) only after any callback still running on `queue` has returned.
        // `stop()` is never called from the callback, so this can't deadlock.
        queue.sync {}
        FSEventStreamRelease(stopping)
    }

    deinit { stop() }

    /// Anything outside `.git`, plus the few things inside it that move a diff: `HEAD`, the index and refs (a commit or a
    /// checkout). Object writes, logs and lock files are noise.
    static func isRelevant(_ path: String, gitDirs: [String] = []) -> Bool {
        for dir in gitDirs where path.hasPrefix(dir + "/") {
            return isGitFileRelevant(path[path.index(path.startIndex, offsetBy: dir.count + 1)...])
        }
        guard let range = path.range(of: "/.git/") else { return !path.hasSuffix("/.git") }
        let inside = path[range.upperBound...]
        return isGitFileRelevant(inside)
    }

    /// `inside` is relative to a git directory. `packed-refs` moves when refs are packed (a base branch changing).
    private static func isGitFileRelevant(_ inside: Substring) -> Bool {
        inside == "HEAD" || inside == "index" || inside == "packed-refs" || inside.hasPrefix("refs/")
    }
}
