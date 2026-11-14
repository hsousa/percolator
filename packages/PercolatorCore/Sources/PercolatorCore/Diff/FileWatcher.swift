import CoreServices
import Foundation
import os

/// Stops a running watch. Safe to call more than once.
protocol FileWatchHandle: Sendable {
    func stop()
    /// False when the watch never started (FSEvents refused the folder): the caller polls instead.
    var isWatching: Bool { get }
    /// Returns once the watch reports changes (the stream's start, which `watch` doesn't wait for, has run). Callers await
    /// it before reading the state it guards, so no change falls between the read and the stream; it never blocks a
    /// thread.
    func started() async
}

extension FileWatchHandle {
    var isWatching: Bool { true }
    func started() async {}
}

/// One FSEvents callback's worth of changes.
struct FileEvents: Sendable, Equatable {
    /// The relevant changed paths (see `FSEventsWatcher.isRelevant`).
    var paths: [String]
    /// FSEvents coalesced or lost events (`MustScanSubDirs` on a relevant path, `UserDropped`, `KernelDropped`) or the
    /// watched root moved (`RootChanged`): anything may have changed, not just `paths`' parents.
    var rescan = false
}

/// Reports that something under a folder changed. Coalesced by the system, not per file: callers recompute and compare.
/// `gitDirs` are git directories outside `root` (a linked worktree's `.git` is a file; its HEAD and index live elsewhere):
/// their HEAD, index and refs count. `sharedGitDirs` is the common directory of a linked worktree, which other worktrees
/// write to as well: only its refs and `packed-refs` count (a base branch moving), never its own HEAD or index.
/// `onChange` gets the batch's relevant paths (absolute, as FSEvents reports them: canonical) and whether FSEvents asked
/// for a rescan (`FileEvents.rescan`); a batch with neither is never delivered. A stream reports changes made once it
/// runs: `FileWatchHandle.started()`.
protocol FileWatching: Sendable {
    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle
    /// Watches `root` alone, reporting only events whose path passes `isRelevant` (replacing the default git-aware filter).
    func watch(_ root: URL, isRelevant: @escaping @Sendable (String) -> Bool, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle
}

extension FileWatching {
    /// Watchers without per-path events (test fakes) report every change and ignore the filter.
    func watch(_ root: URL, isRelevant: @escaping @Sendable (String) -> Bool, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
        watch(root, gitDirs: [], sharedGitDirs: [], onChange: { _ in onChange() })
    }
}

struct FSEventsWatching: FileWatching {
    var latency: TimeInterval

    init(latency: TimeInterval = 0.1) {
        self.latency = latency
    }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        FSEventsWatcher(root: root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs, latency: latency, onChange: onChange)
    }

    func watch(_ root: URL, isRelevant: @escaping @Sendable (String) -> Bool, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
        FSEventsWatcher(root: root, latency: latency, isRelevant: isRelevant, onChange: { _ in onChange() })
    }
}

/// Lets FSEvents callbacks through to `onChange` until closed. `close()` waits only for a delivery already running
/// (never for the stream's queue, where a start may be stuck in fseventsd, #617), so no `onChange` runs after it
/// returns. Recursive: a callback that stops its own watch doesn't deadlock. Callers stop a watch outside any lock their
/// `onChange` takes.
final class FileWatchGate: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var open = true

    func deliver(_ body: () -> Void) {
        lock.withLock { if open { body() } }
    }

    func close() {
        lock.withLock { open = false }
    }
}

/// An FSEvents stream over a folder, delivering on its own serial queue.
final class FSEventsWatcher: FileWatchHandle, @unchecked Sendable {
    private final class Box {
        let onChange: @Sendable (FileEvents) -> Void
        let gitDirs: [String]
        let sharedGitDirs: [String]
        let isRelevant: (@Sendable (String) -> Bool)?
        let gate: FileWatchGate
        init(
            gitDirs: [String], sharedGitDirs: [String], isRelevant: (@Sendable (String) -> Bool)?, gate: FileWatchGate,
            _ onChange: @escaping @Sendable (FileEvents) -> Void
        ) {
            self.gate = gate
            self.gitDirs = gitDirs
            self.sharedGitDirs = sharedGitDirs
            self.isRelevant = isRelevant
            self.onChange = onChange
        }
    }

    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "percolator.file-watcher")
    private let gate = FileWatchGate()

    /// `isRelevant`, when given, replaces the default filter (`isRelevant(_:gitDirs:sharedGitDirs:)`). `start` is a test
    /// seam standing in for `FSEventStreamStart`.
    init(
        root: URL, gitDirs: [URL] = [], sharedGitDirs: [URL] = [], latency: TimeInterval,
        isRelevant: (@Sendable (String) -> Bool)? = nil, start: @escaping @Sendable (FSEventStreamRef) -> Bool = { FSEventStreamStart($0) },
        onChange: @escaping @Sendable (FileEvents) -> Void
    ) {
        let gitPaths = gitDirs.map { $0.canonicalized.path }
        let sharedPaths = sharedGitDirs.map { $0.canonicalized.path }
        let box = Box(gitDirs: gitPaths, sharedGitDirs: sharedPaths, isRelevant: isRelevant, gate: gate, onChange)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let events = FSEventsWatcher.events(
                Array(changed.prefix(count)), flags: Array(UnsafeBufferPointer(start: flags, count: count)),
                gitDirs: box.gitDirs, sharedGitDirs: box.sharedGitDirs, isRelevant: box.isRelevant
            )
            if let events { box.gate.deliver { box.onChange(events) } }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot
        )
        let paths = [root.path] + gitPaths + sharedPaths.filter { !gitPaths.contains($0) }
        guard let created = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else {
            Unmanaged.passUnretained(box).release() // balances passRetained: no stream owns the context
            // A caller with its own filter (config watches) logs the refusal itself.
            if isRelevant == nil {
                Logger(subsystem: "dev.percolator.daemon", category: "diff").error("Couldn't watch \(root.path, privacy: .public)")
            }
            return
        }
        FSEventStreamSetDispatchQueue(created, queue)
        // `FSEventStreamStart` is a synchronous round trip to fseventsd that took up to 8 s under a loaded full Core run
        // (#563), and every caller is an actor on the cooperative pool: start on the stream's own queue. The stream
        // reports changes from its registration on (`SinceNow`): callers `await started()` before reading what it
        // guards. `stop()`'s teardown is queued after this on the same queue.
        nonisolated(unsafe) let starting = created
        queue.async { _ = start(starting) }
        stream = created
    }

    var isWatching: Bool { lock.withLock { stream != nil } }

    /// The start was queued on `queue` before this could be called, so a block queued now runs after it. A cancelled caller
    /// returns at once: a start stuck in a pegged fseventsd must not hold it (#599).
    func started() async {
        guard isWatching else { return }
        let waiter = StartWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                waiter.set(done)
                queue.async { waiter.resume() }
            }
        } onCancel: {
            waiter.resume()
        }
    }

    /// Resumes `started()`'s continuation once: the queued block or the cancellation, whichever comes first (a
    /// cancellation before the continuation exists resumes it as soon as it is set).
    private final class StartWaiter: Sendable {
        private let state = OSAllocatedUnfairLock<(continuation: CheckedContinuation<Void, Never>?, done: Bool)>(
            initialState: (nil, false)
        )

        func set(_ continuation: CheckedContinuation<Void, Never>) {
            let done = state.withLock { state -> Bool in
                if !state.done { state.continuation = continuation }
                return state.done
            }
            if done { continuation.resume() }
        }

        func resume() {
            let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
                guard !state.done else { return nil }
                state.done = true
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume()
        }
    }

    func stop() {
        let stopping = lock.withLock { () -> FSEventStreamRef? in
            defer { stream = nil }
            return stream
        }
        guard let stopping else { return }
        // No `onChange` once this returns: the gate waits only for a delivery already running, never for `queue`, where a
        // start may be stuck in fseventsd (#617). Callers are actors, `defer`s and `deinit`s on the cooperative pool.
        gate.close()
        // The teardown is queued, not awaited: after the start queued there (a stop never precedes it). Release (which
        // frees the callback's context) is queued again from the invalidate, so it runs after any callback queued before
        // the invalidate.
        nonisolated(unsafe) let stream = stopping
        let queue = queue
        queue.async {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            queue.async { FSEventStreamRelease(stream) }
        }
    }

    deinit { stop() }

    /// Anything outside `.git`, plus the few things inside it that move a diff: `HEAD`, the index and refs (a commit or a
    /// checkout). Object writes, logs and lock files are noise.
    ///
    /// A path under one of `gitDirs` is judged like `.git`; under `sharedGitDirs` (a linked worktree's common directory,
    /// which every worktree writes to) only refs and `packed-refs` count. A worktree's own directory usually sits inside the
    /// common one (`.git/worktrees/<name>`), so `gitDirs` is checked first.
    static let droppedFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
    )
    static let mustScanFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)

    /// One callback's `paths` and `flags` (paired by index) as `FileEvents`: relevant paths kept; a drop or root change
    /// (any path) or a must-scan on a relevant path sets `rescan`. Nil when neither remains.
    /// `isRelevant`, when given, replaces the git-aware filter.
    static func events(
        _ paths: [String], flags: [FSEventStreamEventFlags], gitDirs: [String], sharedGitDirs: [String],
        isRelevant filter: (@Sendable (String) -> Bool)? = nil
    ) -> FileEvents? {
        var result = FileEvents(paths: [])
        for (index, path) in paths.enumerated() {
            let flag = index < flags.count ? flags[index] : 0
            let relevant = filter?(path) ?? isRelevant(path, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs)
            if relevant { result.paths.append(path) }
            if flag & droppedFlags != 0 || (relevant && flag & mustScanFlag != 0) { result.rescan = true }
        }
        return result.paths.isEmpty && !result.rescan ? nil : result
    }

    static func isRelevant(_ path: String, gitDirs: [String] = [], sharedGitDirs: [String] = []) -> Bool {
        for dir in gitDirs where path.hasPrefix(dir + "/") {
            return isGitFileRelevant(path[path.index(path.startIndex, offsetBy: dir.count + 1)...])
        }
        for dir in sharedGitDirs where path.hasPrefix(dir + "/") {
            let inside = path[path.index(path.startIndex, offsetBy: dir.count + 1)...]
            return inside == "packed-refs" || inside.hasPrefix("refs/")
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
