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
        try Self.isInLibrary(url, home: home) || HostBrowser.isGuarded(url.path, opened: opened, home: home)
    }

    /// As above for a folder nobody opened (#1728). Lexical.
    static func mayPrompt(_ url: URL, home: URL) -> Bool {
        isInLibrary(url, home: home) || [home.path, home.canonicalized.path].contains { HostBrowser.isPrivacyProtected(url.path, home: $0) }
    }

    /// Where `url` leads into a folder macOS guards, by itself or through a link, nil when it doesn't. Each link is read before
    /// what it names is touched: resolving the whole path would already be a look inside. An endless chain leads nowhere.
    static func guardedPlace(of url: URL, home: URL) -> URL? {
        var rest = Array(url.standardizedFileURL.pathComponents.dropFirst().reversed()), links = 0
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        while let name = rest.popLast() {
            if name == ".." {
                current = current.deletingLastPathComponent()
                continue
            }
            let next = current.appending(path: name)
            guard !mayPrompt(next, home: home) else { return rest.reversed().reduce(next) { $0.appending(path: $1) } }
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: next.path) else {
                current = next
                continue
            }
            links += 1
            guard links <= 32 else { return nil }
            if target.hasPrefix("/") { current = URL(fileURLWithPath: "/", isDirectory: true) }
            rest += target.split(separator: "/").map(String.init).filter { $0 != "." }.reversed()
        }
        return nil
    }

    private static func isInLibrary(_ url: URL, home: URL) -> Bool {
        [home.path, home.canonicalized.path].contains { HostBrowser.insideHome(url.path, home: $0)?.first == "library" }
    }

    /// Photos' and its kind's: guarded wherever they are, and never a repository.
    private static func isMediaLibrary(_ name: String) -> Bool {
        ["photoslibrary", "musiclibrary", "tvlibrary"].contains((name as NSString).pathExtension.lowercased())
    }

    private func isPrivacyProtected(_ url: URL) -> Bool {
        HostBrowser.isPrivacyProtected(url.path, home: home.path) || HostBrowser.isPrivacyProtected(url.path, home: home.canonicalized.path)
    }
}
