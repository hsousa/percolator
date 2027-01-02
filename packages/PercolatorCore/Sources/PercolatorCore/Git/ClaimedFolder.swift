import Foundation
import os
import PercolatorProtocol

/// The folder a clone or a new project goes in, and how to take back what was put there.
struct ClaimedFolder: Sendable {
    let claim: ProjectDestination.Claim
    private let device: dev_t
    private let inode: ino_t

    /// Nil when the folder is gone again.
    init?(_ claim: ProjectDestination.Claim) {
        var info = stat()
        guard lstat(claim.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        self.claim = claim
        (device, inode) = (info.st_dev, info.st_ino)
    }

    /// `ProjectDestination.claim` within `host.browse`'s deadline. One that comes through after it is given back.
    static func claim(parent: String, name: String, home: URL) async throws -> ClaimedFolder {
        let abandoned = OSAllocatedUnfairLock(initialState: false)
        do {
            return try await Deadline.run(seconds: HostBrowser.timeoutSeconds, timeoutMessage: HostBrowser.timeoutMessage) {
                let claim = try ProjectDestination(home: home).claim(parent: parent, name: name)
                guard !abandoned.withLock({ $0 }), let folder = ClaimedFolder(claim) else {
                    claim.release()
                    throw ProtocolError(code: .internalError, message: HostBrowser.timeoutMessage)
                }
                return folder
            }
        } catch {
            abandoned.withLock { $0 = true }
            throw HostBrowser(home: home).explaining(error, path: parent, recentProjectPath: nil)
        }
    }

    func size() -> Int64 {
        let files = FileManager.default.enumerator(at: claim.url, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    /// Empties the claimed folder and removes the folders the claim made. Never touches a folder put in its place since.
    /// False when something stays behind.
    func remove() -> Bool {
        let path = claim.url.path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            claim.release()
            return true
        }
        guard info.st_dev == device, info.st_ino == inode else { return true }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            try? FileManager.default.removeItem(atPath: path + "/" + name)
        }
        let isEmpty = (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty ?? false
        claim.release()
        return isEmpty
    }
}
