import CoreServices
import Foundation

/// Stops a running watch. Safe to call more than once.
protocol FileWatchHandle: Sendable {
    func stop()
}

/// Reports that something under a folder changed. Coalesced by the system, not per file: callers recompute and compare.
protocol FileWatching: Sendable {
    func watch(_ root: URL, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle
}

struct FSEventsWatching: FileWatching {
    var latency: TimeInterval

    init(latency: TimeInterval = 0.1) {
        self.latency = latency
    }

    func watch(_ root: URL, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
        FSEventsWatcher(root: root, latency: latency, onChange: onChange)
    }
}

/// An FSEvents stream over a folder, delivering on its own serial queue.
final class FSEventsWatcher: FileWatchHandle, @unchecked Sendable {
    private final class Box {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    }

    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "percolator.file-watcher")

    init(root: URL, latency: TimeInterval, onChange: @escaping @Sendable () -> Void) {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Box(onChange)).toOpaque(), retain: nil,
            release: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if changed.prefix(count).contains(where: FSEventsWatcher.isRelevant) { box.onChange() }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
        )
        guard let created = FSEventStreamCreate(
            nil, callback, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else { return }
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
        FSEventStreamRelease(stopping)
    }

    deinit { stop() }

    /// Anything outside `.git`, plus the few things inside it that move a diff: `HEAD`, the index and refs (a commit or a
    /// checkout). Object writes, logs and lock files are noise.
    static func isRelevant(_ path: String) -> Bool {
        guard let range = path.range(of: "/.git/") else { return !path.hasSuffix("/.git") }
        let inside = path[range.upperBound...]
        return inside == "HEAD" || inside == "index" || inside.hasPrefix("refs/")
    }
}
