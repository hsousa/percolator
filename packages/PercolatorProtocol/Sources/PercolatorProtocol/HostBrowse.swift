import Foundation

/// `host.browse`: one folder on the host, for Add Project. Folders only, hidden (dot) names skipped. Added in 42 (#208).
public struct HostBrowseParams: Codable, Hashable, Sendable {
    /// Absolute path (a leading `~` is the host's home). Nil: the parent folder of the project used last in `space`, else
    /// of the one used last in any space, else home.
    public var path: String?
    /// The space a project is being added to; only read without a `path`. Malformed reads nil. Added in 269 (#1725); an
    /// older daemon ignores it.
    public var space: SpaceID?

    public init(path: String? = nil, space: SpaceID? = nil) {
        self.path = path
        self.space = space
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        space = try? container.decodeIfPresent(SpaceID.self, forKey: .space)
    }
}

/// Why to warn before a folder becomes a project (ADR 0007: warned, never refused). Classified by the daemon
/// (`FolderRisks`), worded by `FolderRiskText`. Added in 271 (#544).
public enum FolderRisk: String, Codable, Hashable, Sendable, CaseIterable {
    /// The host's home folder.
    case home
    /// A folder the home folder is in, `/` included.
    case aboveHome
    /// In iCloud Drive, or in a Desktop or Documents that syncs with it.
    case iCloud
    /// A newer daemon's.
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// `host.checkDestination`: whether a cloned or new project can go at `name` in `parent`. Reads only: nothing is created.
/// Added in 269 (#1725).
public struct HostDestinationParams: Codable, Hashable, Sendable {
    /// Absolute path (a leading `~` is the host's home); it may not exist yet.
    public var parent: String
    /// The project's folder name. Nil (not known yet): only whether a folder can be made in `parent`.
    public var name: String?
    /// The folder the person opened, or `parent` itself once they confirm. Outside it the daemon doesn't look into a folder
    /// macOS guards, which could prompt on the host's screen: it answers `unchecked`.
    public var opened: String?

    public init(parent: String, name: String? = nil, opened: String? = nil) {
        self.parent = parent
        self.name = name
        self.opened = opened
    }
}

/// `host.checkDestination`'s answer. Added in 269 (#1725).
public struct HostDestination: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable {
        /// Nothing is there: the folder is created once the person confirms.
        case newFolder
        /// An empty folder is there and is used.
        case emptyFolder
        case notEmpty
        /// A file is there, or where one of the parent folders would be.
        case notAFolder
        case notWritable
        case invalidName
        /// macOS guards the folder and the person hasn't opened it: asked again, as `opened`, once they confirm.
        case unchecked
        /// A state this version doesn't know: refused.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    /// Where the project would go (`parent` itself without a name), symlinks resolved as far as it exists.
    public var path: String
    /// The parent folder, resolved the same way.
    public var parent: String
    /// The host's home, to shorten `path` with.
    public var home: String
    public var state: State
    /// `parent` doesn't exist yet and is created along with the project's folder.
    public var createsParent: Bool
    /// What to warn about in a project there; nil when none can go there. Added in 271 (#544).
    public var risk: FolderRisk?

    public init(path: String, parent: String, home: String, state: State, createsParent: Bool = false, risk: FolderRisk? = nil) {
        self.path = path
        self.parent = parent
        self.home = home
        self.state = state
        self.createsParent = createsParent
        self.risk = risk
    }

    /// A project can go there.
    public var isAvailable: Bool { state == .newFolder || state == .emptyFolder }
}

/// `host.repositories`: the git repositories directly in a folder that isn't in one, which could each be a project. Reads
/// only. Added in 278 (#1727).
public struct HostRepositoriesParams: Codable, Hashable, Sendable {
    /// Absolute path (a leading `~` is the host's home).
    public var path: String
    /// As `HostDestinationParams.opened`: the folder the person opened, or `path` itself once they confirm.
    public var opened: String?

    public init(path: String, opened: String? = nil) {
        self.path = path
        self.opened = opened
    }
}

/// `host.repositories`' answer. Repositories that already are projects, linked worktrees and symlinks are left out. Added in
/// 278 (#1727).
public struct HostRepositories: Codable, Hashable, Sendable {
    /// The folder, symlinks resolved.
    public var path: String
    /// The repositories' folder names, in Finder order. None for a folder inside a repository.
    public var names: [String]
    /// The folder holds more than the daemon looks at or lists.
    public var isPartial: Bool
    /// macOS guards the folder and the person hasn't opened it: asked again, as `opened`, once they confirm.
    public var unchecked: Bool

    public init(path: String, names: [String] = [], isPartial: Bool = false, unchecked: Bool = false) {
        self.path = path
        self.names = names
        self.isPartial = isPartial
        self.unchecked = unchecked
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
    /// What to warn about before this folder becomes a project. Added in 271 (#544).
    public var risk: FolderRisk?

    public init(
        name: String, isRepo: Bool = false, hasConfig: Bool = false, projectID: ProjectID? = nil, unreadable: Bool = false, risk: FolderRisk? = nil
    ) {
        self.name = name
        self.isRepo = isRepo
        self.hasConfig = hasConfig
        self.projectID = projectID
        self.unreadable = unreadable
        self.risk = risk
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
    /// What to warn about before the work tree becomes a project. Added in 271 (#544).
    public var risk: FolderRisk?

    public init(path: String, projectID: ProjectID? = nil, risk: FolderRisk? = nil) {
        self.path = path
        self.projectID = projectID
        self.risk = risk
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
    /// What to warn about before `path` itself becomes a project. Added in 271 (#544).
    public var risk: FolderRisk?

    public init(
        path: String, home: String, parent: String?, projectID: ProjectID? = nil, repository: HostRepository? = nil,
        entries: [HostEntry], places: [String], projectFolders: [ProjectFolder], risk: FolderRisk? = nil
    ) {
        self.path = path
        self.home = home
        self.parent = parent
        self.projectID = projectID
        self.repository = repository
        self.entries = entries
        self.places = places
        self.projectFolders = projectFolders
        self.risk = risk
    }
}
