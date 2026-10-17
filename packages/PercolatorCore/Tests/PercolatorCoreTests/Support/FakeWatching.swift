import Foundation
import Synchronization
@testable import PercolatorCore

/// A `FileWatching` the test drives: `fire()` stands in for the file system reporting a change.
final class FakeWatching: FileWatching, Sendable {
    private struct State {
        var started = 0
        var stopped = 0
        var callbacks: [Int: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())

    var started: Int { state.withLock { $0.started } }
    var stopped: Int { state.withLock { $0.stopped } }

    func watch(_ root: URL, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
        let id = state.withLock { state -> Int in
            state.started += 1
            state.callbacks[state.started] = onChange
            return state.started
        }
        return Handle(owner: self, id: id)
    }

    func fire() {
        let callbacks = state.withLock { Array($0.callbacks.values) }
        for callback in callbacks { callback() }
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
