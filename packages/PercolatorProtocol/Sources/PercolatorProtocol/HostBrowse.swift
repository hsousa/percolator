import Foundation

/// `host.browse`: one folder on the host, for Add Project. Folders only, hidden (dot) names skipped. Added in 42 (#208).
public struct HostBrowseParams: Codable, Hashable, Sendable {
    /// Absolute path (a leading `~` is the host's home). Nil: the parent folder of the most recently added project,
    /// else home.
    public var path: String?

    public init(path: String? = nil) {
        self.path = path
    }
}

/// A folder in a `HostDirectory`. Added in 42 (#208).
public struct HostEntry: Codable, Hashable, Sendable {
    public var name: String
    /// Has a `.git` file or folder.
    public var isRepo: Bool
    /// Has a `.percolator.json` at its root.
    public var hasConfig: Bool
    /// The project on this host at this folder (symlinks resolved).
    public var projectID: ProjectID?
    /// The daemon may not list it (permissions); navigating into it fails with `permissionDenied`.
    public var unreadable: Bool

    public init(name: String, isRepo: Bool = false, hasConfig: Bool = false, projectID: ProjectID? = nil, unreadable: Bool = false) {
        self.name = name
        self.isRepo = isRepo
        self.hasConfig = hasConfig
        self.projectID = projectID
        self.unreadable = unreadable
    }
}

/// A folder holding projects on this host, with how many. Added in 42 (#208).
public struct ProjectFolder: Codable, Hashable, Sendable {
    public var path: String
    public var count: Int

    public init(path: String, count: Int) {
        self.path = path
        self.count = count
    }
}

/// The git work tree containing a `HostDirectory`'s folder. Added in 42 (#208).
public struct HostRepository: Codable, Hashable, Sendable {
    /// The work tree root: the nearest ancestor-or-self with a `.git` file or folder.
    public var path: String
    /// The project at `path`, if any.
    public var projectID: ProjectID?

    public init(path: String, projectID: ProjectID? = nil) {
        self.path = path
        self.projectID = projectID
    }
}

/// `host.browse`'s answer. Added in 42 (#208).
public struct HostDirectory: Codable, Hashable, Sendable {
    /// Absolute, symlink-resolved.
    public var path: String
    public var home: String
    /// Nil at `/`.
    public var parent: String?
    /// The project at `path` itself, if any.
    public var projectID: ProjectID?
    /// The git work tree containing `path` (`path` itself when it is a repo root); nil outside a repo. Added in 42 (#208).
    public var repository: HostRepository?
    /// Sorted by name (Finder order).
    public var entries: [HostEntry]
    /// Home first, then the standard folders that exist (Desktop, Documents, Developer).
    public var places: [String]
    /// Parent folders of this host's projects: most projects first, then by path.
    public var projectFolders: [ProjectFolder]

    public init(
        path: String, home: String, parent: String?, projectID: ProjectID? = nil, repository: HostRepository? = nil,
        entries: [HostEntry], places: [String], projectFolders: [ProjectFolder]
    ) {
        self.path = path
        self.home = home
        self.parent = parent
        self.projectID = projectID
        self.repository = repository
        self.entries = entries
        self.places = places
        self.projectFolders = projectFolders
    }
}
