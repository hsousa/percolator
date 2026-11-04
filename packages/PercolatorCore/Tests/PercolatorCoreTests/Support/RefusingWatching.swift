import Foundation
import Synchronization
@testable import PercolatorCore

/// A `FileWatching` whose every watch FSEvents refused (`isWatching == false`).
final class RefusingWatching: FileWatching, Sendable {
    let started = Mutex(0)

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        started.withLock { $0 += 1 }
        return Refused()
    }

    private struct Refused: FileWatchHandle {
        func stop() {}
        var isWatching: Bool { false }
    }
}
