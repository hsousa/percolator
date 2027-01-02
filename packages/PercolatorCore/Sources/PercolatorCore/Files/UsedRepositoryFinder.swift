import Foundation
import PercolatorProtocol

/// Builds `host.usedRepositories`' answer (#1728): the repositories the conversations ran in that could be projects. No git
/// process. A folder macOS guards is looked into only with `includesGuarded`.
struct UsedRepositoryFinder: Sendable {
    /// The host's home (a temp folder in tests).
    let home: URL
    /// `FolderRisks.syncedHomeFolders()`; none in tests that don't ask.
    var syncedHomeFolders: Set<String> = []
    var includesGuarded = false
    /// Repositories answered, the ones used last.
    var maxRepositories = 200
    var now = Date()

    static let timeoutSeconds = 30.0
    static let timeoutMessage = "Looking for repositories took too long. Try again."

    static let privacyMessage = "macOS needs permission for Percolator to open some folders. Allow it in System Settings, under Privacy & Security, then try again."

    /// A prompt nobody answered holds the look up until it times out.
    static func explaining(_ error: any Error, includesGuarded: Bool) -> any Error {
        guard includesGuarded, let timeout = error as? ProtocolError, timeout.message == timeoutMessage else { return error }
        return ProtocolError(code: .permissionDenied, message: privacyMessage)
    }

    private enum Place {
        case repository(URL)
        /// macOS guards it.
        case unchecked
    }

    /// `conversations` reads the stores, which may be links into a folder macOS guards themselves.
    func find(reading conversations: ((URL) -> Bool) -> [ProviderID: [StoredConversation]], projects: [Project]) -> HostUsedRepositories {
        var isClosed = false
        let stored = conversations { url in
            guard closedPlace(of: url) != nil else { return true }
            isClosed = true
            return false
        }
        var answer = find(stored, projects: projects)
        answer.unchecked = answer.unchecked || isClosed
        return answer
    }

    func find(_ conversations: [ProviderID: [StoredConversation]], projects: [Project]) -> HostUsedRepositories {
        var answer = HostUsedRepositories(home: home.canonicalized.path)
        var places: [String: Place?] = [:]
        var found: [String: [ProviderID: UsedRepository.Use]] = [:]
        for (provider, stored) in conversations {
            // Each once: a conversation that moved to another home or folder can be in both.
            for conversation in Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { $0.lastUsed >= $1.lastUsed ? $0 : $1 }).values {
                let place = places[conversation.folder] ?? self.place(of: conversation.folder, projects: projects)
                places[conversation.folder] = .some(place)
                switch place {
                case nil: continue
                case .unchecked: answer.unchecked = true
                case .repository(let root):
                    var use = found[root.path]?[provider] ?? UsedRepository.Use(provider: provider, conversations: 0, lastUsed: .distantPast)
                    use.conversations += 1
                    use.lastUsed = max(use.lastUsed, min(conversation.lastUsed, now))
                    found[root.path, default: [:]][provider] = use
                }
            }
        }
        let risks = FolderRisks(home: home, syncedHomeFolders: syncedHomeFolders)
        let repositories = found.map { path, uses in
            UsedRepository(
                path: path, uses: uses.values.sorted { ($1.lastUsed, $0.provider) < ($0.lastUsed, $1.provider) }, risk: risks.risk(of: path))
        }
        answer.repositories = Array(repositories.sorted { ($1.lastUsed, $0.path) < ($0.lastUsed, $1.path) }.prefix(maxRepositories))
        return answer
    }

    /// The main checkout of the repository around `folder`. Nil when there is none, when it is gone, or is a project.
    private func place(of folder: String, projects: [Project]) -> Place? {
        guard folder.hasPrefix("/"), !folder.contains("\0") else { return nil }
        let asked = URL(fileURLWithPath: folder, isDirectory: true)
        if let closed = closedPlace(of: asked) { return unchecked(closed, projects: projects) }
        let url = asked.canonicalized
        guard Self.isFolder(url), var root = HostBrowser.repository(containing: url) else { return nil }
        if ProjectIdentityDetector.isLinkedWorktree(root) {
            guard let main = ProjectIdentityDetector.mainCheckout(ofWorktree: root) else { return nil }
            if let closed = closedPlace(of: main) { return unchecked(closed, projects: projects) }
            root = main.canonicalized
            guard ProjectIdentityDetector.isRepository(root) else { return nil }
        }
        // `app/.git` can be a bare repository with the worktrees beside it: nothing is checked out in `app`.
        guard !ProjectIdentityDetector.isBareRepository(root) else { return nil }
        let caseInsensitive = root.isOnCaseInsensitiveVolume
        return projects.contains { URL.pathsMatch($0.path, root.path, caseInsensitive: caseInsensitive) } ? nil : .repository(root)
    }

    /// The guarded place `url` leads to, when nobody asked to look there or macOS refuses; nil when it can be looked into.
    private func closedPlace(of url: URL) -> URL? {
        guard let guarded = HostRepositoryFinder.guardedPlace(of: url, home: home) else { return nil }
        return includesGuarded && !Self.isDenied(guarded) ? nil : guarded
    }

    /// Opening it is what makes macOS ask.
    private static func isDenied(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor < 0 else {
            close(descriptor)
            return false
        }
        return errno == EPERM || errno == EACCES
    }

    /// Nothing to ask about when it is in a project: judged by the path alone.
    private func unchecked(_ url: URL, projects: [Project]) -> Place? {
        let folder = HostBrowser.lowercasedComponents(url.path)
        return projects.contains { folder.starts(with: HostBrowser.lowercasedComponents($0.path)) } ? nil : .unchecked
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
