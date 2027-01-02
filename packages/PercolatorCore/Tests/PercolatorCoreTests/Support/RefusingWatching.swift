import Foundation
import Synchronization
@testable import PercolatorCore

/// A `FileWatching` whose every watch FSEvents refused (`isWatching == false`).
final class RefusingWatching: FileWatching, Sendable {
    let started = Mutex(0)
    private let first: FakeWatching?

    /// `first`: takes the first watch; every later one is refused.
    init(after first: FakeWatching? = nil) {
        self.first = first
    }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        let count = started.withLock { $0 += 1; return $0 }
        if count == 1, let first { return first.watch(root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs, onChange: onChange) }
        return Refused()
    }

    private struct Refused: FileWatchHandle {
        func stop() {}
        var isWatching: Bool { false }
    }
}
