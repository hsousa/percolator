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
        var gitDirs: [[URL]] = []
        var sharedGitDirs: [[URL]] = []
    }

    private let state = Mutex(State())

    var started: Int { state.withLock { $0.started } }
    var gitDirs: [[URL]] { state.withLock { $0.gitDirs } }
    var sharedGitDirs: [[URL]] { state.withLock { $0.sharedGitDirs } }
    var stopped: Int { state.withLock { $0.stopped } }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        let id = state.withLock { state -> Int in
            state.started += 1
            state.callbacks[state.started] = onChange
            state.gitDirs.append(gitDirs)
            state.sharedGitDirs.append(sharedGitDirs)
            return state.started
        }
        return Handle(owner: self, id: id)
    }

    func fire(_ paths: [String] = [], rescan: Bool = false) {
        let callbacks = state.withLock { Array($0.callbacks.values) }
        for callback in callbacks { callback(FileEvents(paths: paths, rescan: rescan)) }
    }

    private struct Handle: FileWatchHandle {
        let owner: FakeWatching
        let id: Int
        func stop() {
            owner.state.withLock { state in
                if state.callbacks.removeValue(forKey: id) != nil { state.stopped += 1 }
            }
        }
    }
}
