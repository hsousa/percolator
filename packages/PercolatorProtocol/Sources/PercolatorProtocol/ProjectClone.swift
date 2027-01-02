import Foundation

/// `project.clone`: clones a repository on the host and adds it as a project once it is there. Answered with the clone as
/// it starts; `project.clones` says how it goes, whoever still watches. Added in 275 (#1726).
public struct ProjectCloneParams: Codable, Hashable, Sendable {
    /// Any spelling `CloneSource` reads.
    public var url: String
    /// The folder the project's goes in, absolute (a leading `~` is the host's home); made when it doesn't exist.
    public var parent: String
    /// The project's folder name; nil = the repository's.
    public var name: String?
    /// As `ProjectAddParams.space`.
    public var space: SpaceID?

    public init(url: String, parent: String, name: String? = nil, space: SpaceID? = nil) {
        self.url = url
        self.parent = parent
        self.name = name
        self.space = space
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        parent = try container.decode(String.self, forKey: .parent)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        space = try? container.decodeIfPresent(SpaceID.self, forKey: .space)
    }
}

/// `project.cancelClone`: stops a running clone and removes what it made, or forgets one that ended. Added in 275 (#1726).
public struct ProjectCloneTarget: Codable, Hashable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}

/// One clone on the host: running, or ended and kept a while for the client that started it. Live state, never persisted.
/// Added in 275 (#1726).
public struct ProjectClone: Codable, Hashable, Sendable, Identifiable {
    public enum Phase: String, Codable, Hashable, Sendable {
        /// Until git reports objects.
        case connecting
        case receiving
        case resolving
        case checkingOut
        /// The files are there; the project is being added. Too late to cancel.
        case adding
        /// `projectID` is the project.
        case finished
        /// `failure` says why; nothing was left behind but for its `leftFiles`.
        case failed
        /// A newer daemon's: still running.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var id: String
    /// `CloneSource.url`: what Try Again clones.
    public var url: String
    /// The project's folder, absolute.
    public var path: String
    public var space: SpaceID?
    public var phase: Phase
    /// Of the phase, 0...100; nil where git gives none.
    public var percent: Int?
    public var projectID: ProjectID?
    public var failure: ProjectCloneFailure?

    public init(
        id: String, url: String, path: String, space: SpaceID? = nil, phase: Phase = .connecting, percent: Int? = nil,
        projectID: ProjectID? = nil, failure: ProjectCloneFailure? = nil
    ) {
        self.id = id
        self.url = url
        self.path = path
        self.space = space
        self.phase = phase
        self.percent = percent
        self.projectID = projectID
        self.failure = failure
    }

    public var isRunning: Bool { phase != .finished && phase != .failed }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        url = try container.decode(String.self, forKey: .url)
        path = try container.decode(String.self, forKey: .path)
        space = try? container.decodeIfPresent(SpaceID.self, forKey: .space)
        phase = try container.decode(Phase.self, forKey: .phase)
        percent = (try? container.decodeIfPresent(Int.self, forKey: .percent)).flatMap { $0 }.map { min(max($0, 0), 100) }
        projectID = try? container.decodeIfPresent(ProjectID.self, forKey: .projectID)
        failure = try? container.decodeIfPresent(ProjectCloneFailure.self, forKey: .failure)
    }
}

/// Why a clone failed. Clients word `kind` (`CloneText`); `message` is git's own. Added in 275 (#1726).
public struct ProjectCloneFailure: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// The host over http(s) took no credentials of this Mac's, or none are set up.
        case signIn
        /// The host refused this Mac's SSH keys.
        case sshKey
        /// The host's SSH key isn't known on this Mac, or changed.
        case hostKey
        /// No such repository, or one this Mac's account can't see: hosts don't say which.
        case notFound
        /// The host couldn't be reached.
        case network
        /// git said nothing for too long.
        case stalled
        /// The daemon stopped.
        case interrupted
        case other

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    public var kind: Kind
    public var message: String?
    /// True when something the clone made couldn't be removed; nil otherwise.
    public var leftFiles: Bool?

    public init(kind: Kind, message: String? = nil, leftFiles: Bool? = nil) {
        self.kind = kind
        self.message = message
        self.leftFiles = leftFiles
    }
}

/// `project.clones`: every clone the host knows, oldest first; replaces the list. Added in 275 (#1726).
public struct ProjectClones: Codable, Hashable, Sendable {
    public var clones: [ProjectClone]

    public init(clones: [ProjectClone]) {
        self.clones = clones
    }

    /// Lossy: a bad entry drops itself only.
    public init(from decoder: any Decoder) throws {
        clones = try decoder.container(keyedBy: CodingKeys.self).decodeLossyList(ProjectClone.self, forKey: .clones) ?? []
    }
}
