import Foundation
import PercolatorProtocol

/// Builds `host.repositories`' answer (#1727): the repositories directly in a folder outside git that could each be a
/// project. One level, no git process, no symlink followed. Unconfined, like `HostBrowser`.
struct HostRepositoryFinder: Sendable {
    /// The host's home (a temp folder in tests).
    let home: URL
    /// Folders looked into, in Finder order.
    var maxFolders = 1000
    /// Repositories answered.
    var maxRepositories = 50

    /// `opened`: as `HostRepositoriesParams.opened`.
    func find(in path: String, opened: String?, projects: [Project]) throws -> HostRepositories {
        let asked = URL(fileURLWithPath: try HostBrowser.absolute(path, home: home), isDirectory: true)
        let isConfirmed = opened == path
        guard try isConfirmed || !mayPrompt(asked, opened: opened) else { return HostRepositories(path: asked.path, unchecked: true) }
        let url = asked.canonicalized
        // A link into a folder macOS guards.
        guard try isConfirmed || !mayPrompt(url, opened: opened) else { return HostRepositories(path: url.path, unchecked: true) }
        var answer = HostRepositories(path: url.path)
        guard HostBrowser.repository(containing: url) == nil else { return answer }
        let isProtected = isPrivacyProtected(url)
        let caseInsensitive = url.isOnCaseInsensitiveVolume
        let folders = try DirectoryLister().list(url, foldersOnly: true, includeHidden: false).filter { !$0.isSymlink && $0.isReadable && !Self.isMediaLibrary($0.name) }
        answer.isPartial = folders.count > maxFolders
        for folder in folders.prefix(maxFolders) {
            let child = url.appending(path: folder.name, directoryHint: .isDirectory)
            // Looking into Documents because Home was picked would prompt on the host's screen.
            guard isProtected || !isPrivacyProtected(child), ProjectIdentityDetector.isRepository(child), !ProjectIdentityDetector.isLinkedWorktree(child),
                  !projects.contains(where: { URL.pathsMatch($0.path, child.path, caseInsensitive: caseInsensitive) })
            else { continue }
            guard answer.names.count < maxRepositories else {
                answer.isPartial = true
                break
            }
            answer.names.append(folder.name)
        }
        return answer
    }

    /// Looking at the folders in `url` may prompt on the host's screen. macOS also guards other apps' data in home's Library
    /// (Containers, Group Containers): a look into each of its folders waits for the person to confirm that very one.
    private func mayPrompt(_ url: URL, opened: String?) throws -> Bool {
        let isInLibrary = [home.path, home.canonicalized.path].contains { HostBrowser.insideHome(url.path, home: $0)?.first == "library" }
        return try isInLibrary || HostBrowser.isGuarded(url.path, opened: opened, home: home)
    }

    /// Photos' and its kind's: guarded wherever they are, and never a repository.
    private static func isMediaLibrary(_ name: String) -> Bool {
        ["photoslibrary", "musiclibrary", "tvlibrary"].contains((name as NSString).pathExtension.lowercased())
    }

    private func isPrivacyProtected(_ url: URL) -> Bool {
        HostBrowser.isPrivacyProtected(url.path, home: home.path) || HostBrowser.isPrivacyProtected(url.path, home: home.canonicalized.path)
    }
}
