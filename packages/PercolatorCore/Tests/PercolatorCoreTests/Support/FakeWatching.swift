import Foundation
import Synchronization
@testable import PercolatorCore

extension FileWatching {
    func watch(_ root: URL, gitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        watch(root, gitDirs: gitDirs, sharedGitDirs: [], onChange: onChange)
    }
}

/// A `FileWatching` the test drives: `fire(_:)` stands in for the file system reporting a change.
final class FakeWatching: FileWatching, Sendable {
    private struct State {
        var started = 0
        var stopped = 0
        var callbacks: [Int: @Sendable (FileEvents) -> Void] = [:]
        var roots: [Int: String] = [:]
        var filters: [Int: @Sendable (String) -> Bool] = [:]
        var gitDirs: [[URL]] = []
        var sharedGitDirs: [[URL]] = []
    }

    private let state = Mutex(State())

    var started: Int { state.withLock { $0.started } }
    var gitDirs: [[URL]] { state.withLock { $0.gitDirs } }
    var sharedGitDirs: [[URL]] { state.withLock { $0.sharedGitDirs } }
    var stopped: Int { state.withLock { $0.stopped } }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        register(root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs, filter: nil, onChange: onChange)
    }

    /// Like the real stream, keeps the caller's filter: `fire(path:)` reports through it, `fire()` bypasses it.
    func watch(_ root: URL, isRelevant: @escaping @Sendable (String) -> Bool, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
        register(root, gitDirs: [], sharedGitDirs: [], filter: isRelevant, onChange: { _ in onChange() })
    }

    private func register(
        _ root: URL, gitDirs: [URL], sharedGitDirs: [URL], filter: (@Sendable (String) -> Bool)?,
        onChange: @escaping @Sendable (FileEvents) -> Void
    ) -> any FileWatchHandle {
        let id = state.withLock { state -> Int in
            state.started += 1
            state.callbacks[state.started] = onChange
            state.roots[state.started] = root.standardizedFileURL.path
            state.filters[state.started] = filter
            state.gitDirs.append(gitDirs)
            state.sharedGitDirs.append(sharedGitDirs)
            return state.started
        }
        return Handle(owner: self, id: id)
    }

    /// Reports `path` (absolute; pass it canonical, as FSEvents does) to every live watch whose `isRelevant` filter passes
    /// it; a watch without one (the git-aware default) gets it unfiltered, and the watch root isn't checked. Returns how
    /// many watches it reached.
    @discardableResult
    func fire(path: String) -> Int {
        let callbacks = state.withLock { state in
            state.callbacks.filter { id, _ in state.filters[id]?(path) ?? true }.map(\.value)
        }
        for callback in callbacks { callback(FileEvents(paths: [path])) }
        return callbacks.count
    }

    /// Reports `path` only to the live watches of `root` whose `isRelevant` filter passes it. Returns how many it reached.
    @discardableResult
    func fire(path: String, in root: URL) -> Int {
        let rootPath = root.standardizedFileURL.path
        let callbacks = state.withLock { state in
            state.callbacks.filter { id, _ in state.roots[id] == rootPath && (state.filters[id]?(path) ?? true) }.map(\.value)
        }
        for callback in callbacks { callback(FileEvents(paths: [path])) }
        return callbacks.count
    }

    /// Reports a change to every live watch, or (`root`) only to the watches of that folder.
    func fire(_ paths: [String] = [], rescan: Bool = false, in root: URL? = nil) {
        let path = root?.standardizedFileURL.path
        let callbacks = state.withLock { state in
            state.callbacks.filter { id, _ in path == nil || state.roots[id] == path }.map(\.value)
        }
        for callback in callbacks { callback(FileEvents(paths: paths, rescan: rescan)) }
    }

    private struct Handle: FileWatchHandle {
        let owner: FakeWatching
        let id: Int
        func stop() {
            owner.state.withLock { state in
                state.filters[id] = nil
                if state.callbacks.removeValue(forKey: id) != nil { state.stopped += 1 }
            }
        }
    }
}
