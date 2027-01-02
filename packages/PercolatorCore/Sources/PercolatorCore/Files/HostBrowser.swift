import Foundation
import PercolatorProtocol

/// Builds `host.browse`'s answer. Not confined: a connection allowed to send requests already has full authority over
/// the host (paired devices included).
struct HostBrowser: Sendable {
    /// The host's home (the daemon's `NSHomeDirectory()`; a temp folder in tests).
    let home: URL
    var lister = DirectoryLister()
    /// `FolderRisks.syncedHomeFolders()`; none in tests that don't ask.
    var syncedHomeFolders: Set<String> = []

    static let placeNames = ["Desktop", "Documents", "Developer"]
    /// Home children macOS guards with a privacy (TCC) prompt: listing home reads nothing inside them, so showing home
    /// never prompts. Opening one is an explicit action and may prompt, as in Finder.
    static let protectedHomeChildren: Set = ["Desktop", "Documents", "Downloads"]
    /// `host.browse`'s listing budget and the answer when it runs out.
    static let timeoutSeconds = 5.0
    static let timeoutMessage = "Listing the folder took too long. Try again."
    static let privacyMessage = "macOS needs permission for Percolator to open this folder."

    /// Whether macOS guards `path` with a privacy (TCC) prompt: home's Desktop/Documents/Downloads, iCloud Drive
    /// (`~/Library/Mobile Documents`), a volume under `/Volumes`, or anything inside one. Case-insensitive (the
    /// default volume format; a wrong match only changes the error's wording).
    static func isPrivacyProtected(_ path: String, home: String) -> Bool {
        let components = lowercasedComponents(path)
        if components.count >= 3, components[1] == "volumes" { return true }
        guard let rest = insideHome(path, home: home), let first = rest.first else { return false }
        return protectedHomeChildren.contains { $0.lowercased() == first } || isICloudDrive(rest)
    }

    /// macOS may prompt for a look inside `path`, and the person hasn't opened it or a folder around it.
    static func isGuarded(_ path: String, opened: String?, home: URL) throws -> Bool {
        func isProtected(_ path: String) -> Bool { isPrivacyProtected(path, home: home.path) || isPrivacyProtected(path, home: home.canonicalized.path) }
        guard isProtected(path) else { return false }
        guard let opened else { return true }
        func components(_ path: String) -> [String] { URL(fileURLWithPath: path).standardized.pathComponents.map { $0.lowercased() } }
        // Home being open says nothing about the guarded folders in it.
        let around = try absolute(opened, home: home)
        guard isProtected(around) else { return true }
        return !components(path).starts(with: components(around))
    }

    /// `path`'s lowercased components below `home` (none: home itself); nil outside it. Lexical.
    static func insideHome(_ path: String, home: String) -> [String]? {
        let components = lowercasedComponents(path), homeComponents = lowercasedComponents(home)
        return components.starts(with: homeComponents) ? Array(components.dropFirst(homeComponents.count)) : nil
    }

    /// Whether `insideHome`'s components are in iCloud Drive's folder (apps' own iCloud folders included).
    static func isICloudDrive(_ insideHome: [String]) -> Bool { insideHome.starts(with: ["library", "mobile documents"]) }

    /// `path`'s lowercased components, the data volume's own path (`/System/Volumes/Data/Users/…`, which `realpath` keeps)
    /// as the one everything uses (`/Users/…`).
    static func lowercasedComponents(_ path: String) -> [String] {
        let components = URL(fileURLWithPath: path).standardized.pathComponents.map { $0.lowercased() }
        return components.starts(with: dataVolume) ? ["/"] + components.dropFirst(dataVolume.count) : components
    }

    static let dataVolume = ["/", "system", "volumes", "data"]

    /// The folder adding `entry` of the listing makes a project, for its risk: the root of the work tree a link leads into
    /// (`project.add` resolves both), else the folder itself. A folder macOS guards isn't looked into.
    private func added(_ child: URL, resolved: URL) -> String {
        guard resolved.path != child.path, !Self.isPrivacyProtected(resolved.path, home: home.canonicalized.path) else { return resolved.path }
        return Self.repository(containing: resolved)?.path ?? resolved.path
    }

    /// `host.browse`'s failure as the person should read it: a privacy denial or a listing timeout (an unanswered
    /// privacy prompt blocks the listing) on a protected location says macOS needs permission; anything else as is.
    func explaining(_ error: any Error, path: String?, recentProjectPath: String?) -> any Error {
        guard let error = error as? ProtocolError,
              error.code == .permissionDenied || (error.code == .internalError && error.message == Self.timeoutMessage)
        else { return error }
        let attempted: String
        if let path {
            attempted = Self.expand(path, home: home)
        } else if let recentProjectPath {
            attempted = URL(fileURLWithPath: recentProjectPath, isDirectory: true).deletingLastPathComponent().path
        } else {
            return error
        }
        let protected = Self.isPrivacyProtected(attempted, home: home.path)
            || Self.isPrivacyProtected(attempted, home: home.canonicalized.path)
        return protected ? ProtocolError(code: .permissionDenied, message: Self.privacyMessage) : error
    }

    func browse(path: String?, projects: [Project], recentProjectPath: String?) throws -> HostDirectory {
        let url = try resolve(path, recentProjectPath: recentProjectPath)
        let caseInsensitive = url.isOnCaseInsensitiveVolume
        let risks = FolderRisks(home: home, syncedHomeFolders: syncedHomeFolders)
        let isHome = URL.pathsMatch(url.path, home.canonicalized.path, caseInsensitive: caseInsensitive)
        let entries = try lister.list(url, foldersOnly: true, includeHidden: false).map { entry in
            let child = url.appending(path: entry.name, directoryHint: .isDirectory)
            if isHome, Self.protectedHomeChildren.contains(entry.name) {
                return HostEntry(
                    name: entry.name,
                    projectID: Self.project(at: child.path, in: projects, caseInsensitive: caseInsensitive),
                    unreadable: !entry.isReadable, risk: risks.risk(of: child.path)
                )
            }
            let resolved = child.canonicalized
            return HostEntry(
                name: entry.name,
                isRepo: Self.exists(".git", in: child),
                hasConfig: Self.exists(".percolator.json", in: child),
                projectID: Self.project(at: resolved.path, in: projects, caseInsensitive: caseInsensitive),
                unreadable: !entry.isReadable, risk: risks.risk(of: added(child, resolved: resolved))
            )
        }
        return HostDirectory(
            path: url.path,
            home: home.canonicalized.path,
            parent: url.path == "/" ? nil : url.deletingLastPathComponent().path,
            projectID: Self.project(at: url.path, in: projects, caseInsensitive: caseInsensitive),
            repository: Self.repository(containing: url).map { root in
                HostRepository(
                    path: root.path, projectID: Self.project(at: root.path, in: projects, caseInsensitive: caseInsensitive),
                    risk: risks.risk(of: root.path))
            },
            entries: entries,
            places: places(),
            projectFolders: Self.projectFolders(projects),
            risk: risks.risk(of: url.path)
        )
    }

    /// Where a project added to `space` starts (#1725): beside the project used last in that space, else beside the one used
    /// last in any (`browse` falls back to home). An unknown space has none of its own.
    static func recentProjectPath(projects: [Project], sessions: [Session], space: SpaceID?, layout: SidebarLayout?) -> String? {
        if let space, let layout {
            let own = projects.filter { layout.space(containing: $0.id) == space }
            if let path = recentProjectPath(projects: own, sessions: sessions) { return path }
        }
        return recentProjectPath(projects: projects, sessions: sessions)
    }

    /// The path of the listed project used last: the newest of its add date (`Project.createdAt`; `project.add` makes no
    /// session of the person's, #893) and its sessions' creation (any status; never its workspace, which a daemon start can
    /// make, #1635). Equal instants go to the greater id (a session's, else the
    /// project's). Nil when no listed project has either.
    static func recentProjectPath(projects: [Project], sessions: [Session]) -> String? {
        var best: (path: String, at: Date, id: String)?
        func consider(_ path: String, _ at: Date, _ id: String) {
            if let current = best, at < current.at || (at == current.at && id < current.id) { return }
            best = (path, at, id)
        }
        let workspaces = Set(projects.compactMap(\.workspaceSessionID))
        let paths = Dictionary(projects.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
        for project in projects {
            if let added = project.createdAt { consider(project.path, added, project.id.description) }
        }
        for session in sessions where !workspaces.contains(session.id) {
            guard let path = paths[session.projectID] else { continue }
            consider(path, session.createdAt, session.id.description)
        }
        return best?.path
    }

    /// The git work tree holding `url` (canonical): the nearest ancestor-or-self with a `.git` file or folder, as
    /// `git rev-parse --show-toplevel` finds it (and `project.add` maps to). No git process.
    static func repository(containing url: URL) -> URL? {
        var current = url
        while true {
            if exists(".git", in: current) { return current }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { return nil }
            current = parent
        }
    }

    private func resolve(_ path: String?, recentProjectPath: String?) throws -> URL {
        guard let path else {
            if let recentProjectPath {
                let parent = URL(fileURLWithPath: recentProjectPath, isDirectory: true).deletingLastPathComponent()
                if Self.isDirectory(parent), access(parent.path, R_OK | X_OK) == 0 { return parent.canonicalized }
            }
            return home.canonicalized
        }
        let expanded = try Self.absolute(path, home: home)
        let url = URL(fileURLWithPath: expanded, isDirectory: true).canonicalized
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            // Inside a privacy-protected folder the lookup itself is denied: that isn't a missing folder.
            if errno == EACCES || errno == EPERM {
                throw ProtocolError(code: .permissionDenied, message: "Percolator can't read \(url.path).")
            }
            throw ProtocolError(code: .notFound, message: "No such folder: \(url.path)")
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw ProtocolError(code: .invalidRequest, message: "Not a folder: \(url.path)")
        }
        return url
    }

    /// `path` with a leading `~` as the host's home.
    private static func expand(_ path: String, home: URL) -> String {
        path == "~" ? home.path : path.hasPrefix("~/") ? home.path + path.dropFirst() : path
    }

    /// `path` as an absolute one; anything relative, or holding a NUL, is refused.
    static func absolute(_ path: String, home: URL) throws -> String {
        let expanded = expand(path, home: home)
        guard expanded.hasPrefix("/"), !expanded.contains("\0") else {
            throw ProtocolError(code: .invalidRequest, message: "Not an absolute path: \(path)")
        }
        return expanded
    }

    private func places() -> [String] {
        let home = home.canonicalized
        return [home.path] + Self.placeNames.map { home.appending(path: $0, directoryHint: .isDirectory) }.filter(Self.isDirectory).map(\.path)
    }

    static func projectFolders(_ projects: [Project]) -> [ProjectFolder] {
        Dictionary(grouping: projects, by: \.parentPath)
            .map { ProjectFolder(path: $0.key, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func project(at path: String, in projects: [Project], caseInsensitive: Bool) -> ProjectID? {
        projects.first { URL.pathsMatch($0.path, path, caseInsensitive: caseInsensitive) }?.id
    }

    private static func exists(_ name: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: name).path)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
