import Foundation

/// Where a removed worktree waits for deletion (#606): moving it there is one `rename(2)`, so archive and project removal
/// don't wait for a multi-GB tree to be deleted. The deletion runs later, off the cooperative pool.
struct WorktreeTrash: Sendable {
    let root: URL
    /// Moves a folder to a destination on the same volume; throws instead of copying (other volume, permissions).
    var move: @Sendable (_ folder: URL, _ destination: URL) throws -> Void = WorktreeTrash.rename
    /// Deletes a trashed folder and everything in it.
    var delete: @Sendable (URL) async throws -> Void = WorktreeTrash.removeOnThread

    /// Moves `folder` into the trash under a fresh name (`<label>-<uuid>`) and returns where it went. Throws (folder left
    /// in place) when the move can't be a rename; the caller then removes it the slow way. Daemon code calls
    /// `SessionManager.trashOwned` instead: an unclaimed entry is an ownerless remnant (#802).
    func trash(_ folder: URL, label: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let safe = String(label.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }.prefix(64))
        let destination = root.appending(path: "\(safe)-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        try move(folder, destination)
        return destination
    }

    /// Everything in the trash (a previous daemon's unfinished deletions); empty without a trash folder.
    func leftovers() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().map { root.appending(path: $0) }
    }

    /// `rename(2)` itself: `FileManager.moveItem` would fall back to a copy across volumes, as slow as the deletion.
    static func rename(_ folder: URL, _ destination: URL) throws {
        guard Darwin.rename(folder.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Blocking file work on a thread of its own, never the cooperative pool.
    static func removeOnThread(_ folder: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            Thread.detachNewThread {
                continuation.resume(with: Result { try FileManager.default.removeItem(at: folder) })
            }
        }
    }
}
