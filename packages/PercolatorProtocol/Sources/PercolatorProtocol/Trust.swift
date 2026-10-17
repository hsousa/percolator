import Foundation

/// Where a project stands on running the commands its repo commits (`.percolator.json` terminal commands, `env`,
/// `agent.env`, `agent.permissionMode`, `agent.appendSystemPrompt`). Untrusted projects keep working with those ignored.
public enum TrustState: String, Codable, Hashable, Sendable {
    /// The repo commits nothing that needs trust.
    case noCommands
    /// The repo commits commands nobody has approved; they are ignored.
    case untrusted
    /// The approved commands are exactly the repo's current ones, and they are honoured.
    case trusted
    /// Approved before, but the repo's commands changed since: trust is revoked until they are approved again.
    case changed

    /// Tolerant: a state from a newer peer decodes as `untrusted` (the safe reading).
    public init(from decoder: any Decoder) throws {
        self = TrustState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .untrusted
    }
}

/// One repo-committed value that trust gates, as shown to the person before they approve it.
public struct TrustItem: Codable, Hashable, Sendable {
    /// The config file it came from, e.g. `.percolator.json`.
    public var file: String
    /// Dotted config key, e.g. `terminals.build.command`, `env.PATH`, `agent.permissionMode`.
    public var key: String
    public var value: String

    public init(file: String, key: String, value: String) {
        self.file = file
        self.key = key
        self.value = value
    }
}

public struct ProjectTarget: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public init(projectID: ProjectID) { self.projectID = projectID }
}

/// A project's trust state, evaluated from the repo's config files when asked.
public struct ProjectTrustStatus: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var state: TrustState
    /// Identifies exactly `items`; nil when there are none. Pass it to `project.setTrust` to approve what was shown.
    public var hash: String?
    public var items: [TrustItem]

    public init(projectID: ProjectID, state: TrustState, hash: String?, items: [TrustItem]) {
        self.projectID = projectID
        self.state = state
        self.hash = hash
        self.items = items
    }
}

/// Approves (`hash` set) or revokes (`hash` nil) a project's repo-committed commands. An approval names the hash the person
/// reviewed and is refused if the repo's commands no longer hash to it.
public struct SetTrustParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var hash: String?

    public init(projectID: ProjectID, hash: String?) {
        self.projectID = projectID
        self.hash = hash
    }
}
