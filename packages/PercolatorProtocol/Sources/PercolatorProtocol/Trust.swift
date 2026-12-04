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

    /// The files whose whole contents are one item (`.claude/settings.json`, `.mcp.json`, #518), keyed `contents`.
    public static let claudeFiles = [".claude/settings.json", ".mcp.json"]
    public static let contentsKey = "contents"
    /// The value prefix of an item that is a content hash; only those are approvable.
    public static let hashPrefix = "sha256:"
    /// A Claude file's value when it isn't hashed: a link or other non-regular file, past `claudeFileSizeLimit`, unreadable.
    public static let notRegularFile = "not a regular file"
    public static let tooLargeFile = "too large"
    public static let unreadableFile = "unreadable"
    /// Beyond this a Claude file is listed as `tooLargeFile` instead of hashed.
    public static let claudeFileSizeLimit = 8 * 1024 * 1024

    /// A whole Claude project file rather than a config key.
    public var isClaudeFile: Bool { key == Self.contentsKey && Self.claudeFiles.contains(file) }

    /// The hash and size of a `sha256:<64 lowercase hex> (<N> bytes)` value; nil for any other value. THE parser of it.
    public var contentHash: (hex: String, bytes: Int)? {
        guard value.hasPrefix(Self.hashPrefix) else { return nil }
        let rest = value.dropFirst(Self.hashPrefix.count)
        let hex = String(rest.prefix { $0 != " " })
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
              rest.dropFirst(64).hasPrefix(" ("), rest.hasSuffix(" bytes)"),
              let bytes = Int(rest.dropFirst(66).dropLast(7)), bytes >= 0
        else { return nil }
        return (hex, bytes)
    }

    /// THE formatter of a hashed value (`contentHash` reads it back).
    public static func hashValue(hex: String, bytes: Int) -> String { "\(hashPrefix)\(hex) (\(bytes) bytes)" }
}

public struct ProjectTarget: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public init(projectID: ProjectID) { self.projectID = projectID }
}

/// `project.trust`: the project's trust as one checkout launches it. `sessionID` (added in 177, #1271) judges the Claude
/// project files in that session's workspace (what its agents launch with) instead of the project root's; nil = the root.
public struct ProjectTrustTarget: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var sessionID: SessionID?

    public init(projectID: ProjectID, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.sessionID = sessionID
    }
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
/// `sessionID` (added in 177, #1271): approve what `project.trust` showed for that session's workspace.
public struct SetTrustParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var hash: String?
    public var sessionID: SessionID?

    public init(projectID: ProjectID, hash: String?, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.hash = hash
        self.sessionID = sessionID
    }
}

/// `project.trustFile`: one of the Claude project files a trust review lists (`TrustItem.file`, e.g. `.claude/settings.json`).
/// Added in 115 (#744). `sessionID` (added in 177, #1271): the file in that session's workspace instead of the root's.
public struct TrustFileParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var file: String
    public var sessionID: SessionID?

    public init(projectID: ProjectID, file: String, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.file = file
        self.sessionID = sessionID
    }
}

/// One version of a trust file as a review shows it: its text, or why it can't be shown.
public struct TrustFileVersion: Codable, Hashable, Sendable {
    /// The largest version shown; past it only the hash and size are. Keeps a pair well under `FrameCodec.maxFrameLength`.
    public static let maxShownBytes = 1024 * 1024

    /// False: the file wasn't there (now, or when approved).
    public var exists: Bool
    /// The file's UTF-8 text; nil when it doesn't exist or isn't shown (`unshownReason`).
    public var text: String?
    /// Daemon-worded, display only: why an existing file's text isn't shown (too large, not text, a link, unreadable).
    public var unshownReason: String?

    public init(exists: Bool, text: String? = nil, unshownReason: String? = nil) {
        self.exists = exists
        self.text = text
        self.unshownReason = unshownReason
    }

    public static let absent = TrustFileVersion(exists: false)

    private enum CodingKeys: String, CodingKey { case exists, text, unshownReason }

    /// Tolerant: a wrong-typed `text` or `unshownReason` reads nil, a missing or malformed `exists` reads false.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        exists = (try? container.decodeIfPresent(Bool.self, forKey: .exists)) ?? false
        text = try? container.decodeIfPresent(String.self, forKey: .text)
        unshownReason = try? container.decodeIfPresent(String.self, forKey: .unshownReason)
    }
}

/// `project.trustFile`'s answer: the file now and as it was when the project was last approved.
public struct TrustFile: Codable, Hashable, Sendable {
    public var file: String
    public var current: TrustFileVersion
    /// nil: the approved version isn't known (never approved, or approved before the daemon kept copies), so no diff.
    public var approved: TrustFileVersion?

    public init(file: String, current: TrustFileVersion, approved: TrustFileVersion?) {
        self.file = file
        self.current = current
        self.approved = approved
    }

    private enum CodingKeys: String, CodingKey { case file, current, approved }

    /// Tolerant on `approved` (malformed reads nil: no diff); `file` and `current` are required.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        file = try container.decode(String.self, forKey: .file)
        current = try container.decode(TrustFileVersion.self, forKey: .current)
        approved = try? container.decodeIfPresent(TrustFileVersion.self, forKey: .approved)
    }
}
