import Foundation
import PercolatorProtocol
import Synchronization

/// The icon image file each project currently resolves to (an explicit image), shared by
/// `ProjectSettingsService` (writes after each resolve) and `ProjectConfigWatcher` (reads in its event filter), so a
/// change of that file (or in that bundle) refreshes the project's settings like a config edit (#133).
final class IconWatchPaths: Sendable {
    private struct Watched {
        var name: String
        /// Canonical (realpath) absolute path.
        var path: String
        /// An Icon Composer bundle: anything in it counts.
        var isBundle: Bool
    }

    private let paths = Mutex<[ProjectID: Watched]>([:])

    /// Sets (nil: clears) the project's resolved image, `path` relative to `root`.
    func set(_ id: ProjectID, path: String?, root: URL) {
        let watched = path.map { relative in
            let url = root.appending(path: relative).canonicalized
            return Watched(name: url.lastPathComponent, path: url.path, isBundle: IconComposerRenderer.isBundlePath(relative))
        }
        paths.withLock { $0[id] = watched }
    }

    func forget(_ id: ProjectID) { paths.withLock { $0[id] = nil } }

    /// The canonical path watched for `id`, for tests.
    func path(for id: ProjectID) -> String? { paths.withLock { $0[id]?.path } }

    /// `eventPath` (as FSEvents reports it) is the project's resolved image: same final component, then the path as
    /// reported or canonicalized (`/var` vs `/private/var`; a removed file canonicalizes through its folder).
    func matches(_ id: ProjectID, eventPath: String) -> Bool {
        guard let watched = paths.withLock({ $0[id] }) else { return false }
        let url = URL(fileURLWithPath: eventPath)
        if watched.isBundle {
            guard url.pathComponents.contains(watched.name) else { return false }
            return [url.path, url.canonicalized.path].contains { $0 == watched.path || $0.hasPrefix(watched.path + "/") }
        }
        guard url.lastPathComponent == watched.name else { return false }
        return url.path == watched.path || url.canonicalized.path == watched.path
    }
}
