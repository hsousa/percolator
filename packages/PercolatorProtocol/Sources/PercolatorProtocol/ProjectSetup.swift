import Foundation

/// A project's setup with an agent (#1383): whether the Overview still offers it, and the chat that does it; and whether what was
/// set up still works (#1731). Set only by the daemon, persisted in the project row. Added in 272.
public struct ProjectSetup: Codable, Hashable, Sendable {
    /// The person dismissed the first-time card: hidden on every device, for good.
    public var dismissed: Bool
    /// The last setup chat, an agent of the project's workspace; it may be closed.
    public var agentID: AgentID?
    /// The person answered that chat's question or wrote to it. Until then the daemon refuses its settings writes.
    public var answered: Bool
    /// How the files the setup relied on differ now; nil = they don't, or the setup recorded none. Added in 276.
    public var change: ProjectSetupChange?
    /// The `change` the person dismissed or kept the setup for (its id); any other one shows. Added in 276.
    public var dismissedChange: String?
    /// The setup command failed in a new worktree and hasn't worked since. Added in 276.
    public var failure: ProjectSetupFailure?
    /// Files new worktrees got a copy of that are gone from the project folder, root-relative; never empty. Added in 276.
    public var missing: [String]?

    public static let maxMissing = 20

    /// The change to tell the person about: THE rule for the card.
    public var openChange: ProjectSetupChange? { change.flatMap { $0.id == dismissedChange ? nil : $0 } }

    public init(
        dismissed: Bool = false, agentID: AgentID? = nil, answered: Bool = false, change: ProjectSetupChange? = nil, dismissedChange: String? = nil,
        failure: ProjectSetupFailure? = nil, missing: [String]? = nil
    ) {
        self.dismissed = dismissed
        self.agentID = agentID
        self.answered = answered
        self.change = change
        self.dismissedChange = dismissedChange
        self.failure = failure
        self.missing = missing
    }

    private enum CodingKeys: String, CodingKey { case dismissed, agentID, answered, change, dismissedChange, failure, missing }

    /// Tolerant: a malformed field reads as its default (`answered` false is the safe reading).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dismissed = (try? container.decodeIfPresent(Bool.self, forKey: .dismissed)) ?? false
        agentID = (try? container.decodeIfPresent(AgentID.self, forKey: .agentID)) ?? nil
        answered = (try? container.decodeIfPresent(Bool.self, forKey: .answered)) ?? false
        change = (try? container.decodeIfPresent(ProjectSetupChange.self, forKey: .change)) ?? nil
        dismissedChange = (try? container.decodeIfPresent(String.self, forKey: .dismissedChange)) ?? nil
        failure = (try? container.decodeIfPresent(ProjectSetupFailure.self, forKey: .failure)) ?? nil
        missing = container.decodeLossyList(String.self, forKey: .missing, limit: Self.maxMissing).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// What happened to the files a setup relied on (#1731). Added in 276.
public struct ProjectSetupChange: Codable, Hashable, Sendable {
    /// Names this change: the same files in the same state give the same id.
    public var id: String
    /// Sorted by path, never empty.
    public var files: [ProjectSetupFileChange]

    public static let maxFiles = 200

    public init(id: String, files: [ProjectSetupFileChange]) {
        self.id = id
        self.files = files
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        files = container.decodeLossyList(ProjectSetupFileChange.self, forKey: .files, limit: Self.maxFiles) ?? []
        guard !files.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .files, in: container, debugDescription: "a change names its files")
        }
    }
}

/// One file of a `ProjectSetupChange`. Added in 276.
public struct ProjectSetupFileChange: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case added, removed
        /// Gone, with `replacement` new in the same folder.
        case replaced
        /// Another tool's setup file says something else now; also how a newer daemon's kind reads.
        case changed

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .changed
        }
    }

    /// Relative to the project folder.
    public var path: String
    public var kind: Kind
    /// With `.replaced`: the file that took its place.
    public var replacement: String?

    public init(path: String, kind: Kind, replacement: String? = nil) {
        self.path = path
        self.kind = kind
        self.replacement = replacement
    }
}

/// The setup command failed in a new worktree (#1731). Added in 276.
public struct ProjectSetupFailure: Codable, Hashable, Sendable {
    public var command: String
    /// The name its session had.
    public var session: String
    public var exitCode: Int

    public init(command: String, session: String, exitCode: Int) {
        self.command = command
        self.session = session
        self.exitCode = exitCode
    }
}

/// What the daemon remembers about a project's setup to compare the folder with (#1731). Persistence only.
public struct ProjectSetupRecord: Codable, Hashable, Sendable {
    /// A file the setup relied on, as it was then.
    public struct File: Codable, Hashable, Sendable {
        public var path: String
        /// Another tool's setup file: its content counts too.
        public var comparesContent: Bool
        /// Nil: it wasn't there. Else what it was, and with `comparesContent` a hash of it.
        public var state: String?

        public init(path: String, comparesContent: Bool, state: String?) {
            self.path = path
            self.comparesContent = comparesContent
            self.state = state
        }
    }

    /// Nil: no setup chat said (settings written by hand, or saved before 276).
    public var files: [File]?
    /// Per `worktrees.setup.copy` entry, files it matched when last seen: only what was there can be missing.
    public var copied: [String: [String]]
    /// What the open setup chat was last told (`ProjectSetupPrompt.News.key`), and the change in it, which Keep Current dismisses.
    public var told: String?
    public var reviewing: String?

    public init(files: [File]? = nil, copied: [String: [String]] = [:], told: String? = nil, reviewing: String? = nil) {
        self.files = files
        self.copied = copied
        self.told = told
        self.reviewing = reviewing
    }

    /// Tolerant: a malformed field reads as nothing recorded.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = (try? container.decodeIfPresent([File].self, forKey: .files)) ?? nil
        copied = (try? container.decodeIfPresent([String: [String]].self, forKey: .copied)) ?? [:]
        told = (try? container.decodeIfPresent(String.self, forKey: .told)) ?? nil
        reviewing = (try? container.decodeIfPresent(String.self, forKey: .reviewing)) ?? nil
    }
}

/// `project.dismissSetupChange`: `change` is the id of the one the person saw; one that isn't current any more dismisses nothing.
/// Added in 276 (#1731).
public struct DismissSetupChangeParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var change: String

    public init(projectID: ProjectID, change: String) {
        self.projectID = projectID
        self.change = change
    }
}

/// `project.recordSetup`, the setup chat's: the files the saved setup relies on, compared with the project folder from now on. Both
/// lists nil = the person kept the setup as it is: the change this chat was told about is dismissed. Added in 276 (#1731).
public struct RecordSetupParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    /// Root-relative; only whether each is there counts. Ones that aren't there yet are fine.
    public var files: [String]?
    /// Other tools' setup files: their content counts too.
    public var toolFiles: [String]?

    /// Most paths in each list, and bytes in a path.
    public static let maxFiles = 100
    public static let maxPathBytes = 1024

    public init(sessionID: SessionID, files: [String]? = nil, toolFiles: [String]? = nil) {
        self.sessionID = sessionID
        self.files = files
        self.toolFiles = toolFiles
    }
}

/// How a setup went in a throwaway worktree, already removed (`project.testSetup`). Added in 272 (#1383).
public struct ProjectSetupTest: Codable, Hashable, Sendable {
    /// Everything was copied and linked, and the command, if any, exited 0.
    public var passed: Bool
    /// Nil when there is no setup command, or it was stopped.
    public var exitCode: Int?
    public var timedOut: Bool
    public var seconds: Double
    /// What `worktrees.setup.copy` brought over, root-relative; at most `maxCopied`.
    public var copied: [String]
    /// What didn't go as set: a pattern that matches nothing, a file that couldn't be copied or linked.
    public var problems: [String]
    /// The end of what the command printed.
    public var output: String

    public static let maxCopied = 50
    public static let maxOutput = 8_000

    public init(
        passed: Bool, exitCode: Int? = nil, timedOut: Bool = false, seconds: Double = 0, copied: [String] = [], problems: [String] = [],
        output: String = ""
    ) {
        self.passed = passed
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.seconds = seconds
        self.copied = copied
        self.problems = problems
        self.output = output
    }
}
