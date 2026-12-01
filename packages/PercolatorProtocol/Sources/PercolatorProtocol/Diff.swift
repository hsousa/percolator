import Foundation

public enum DiffFileStatus: String, Codable, Hashable, Sendable {
    case added, modified, deleted, renamed, untracked

    /// Tolerant: a status from a newer peer decodes as `modified`.
    public init(from decoder: any Decoder) throws {
        self = DiffFileStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .modified
    }
}

/// One changed file in a session's diff.
public struct DiffFileSummary: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    /// The path before a rename; nil otherwise.
    public var oldPath: String?
    public var status: DiffFileStatus
    public var additions: Int
    public var deletions: Int
    public var isBinary: Bool
    /// Over the daemon's per-file budget: counts only, no hunks (`diff.file` returns none).
    public var tooLarge: Bool
    /// Content hash of this file's diff; a client refetches the file's hunks when it changes.
    public var hash: String

    public var id: String { path }

    public init(
        path: String, oldPath: String? = nil, status: DiffFileStatus, additions: Int, deletions: Int,
        isBinary: Bool = false, tooLarge: Bool = false, hash: String
    ) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.isBinary = isBinary
        self.tooLarge = tooLarge
        self.hash = hash
    }

    private enum CodingKeys: String, CodingKey {
        case path, oldPath, status, additions, deletions, isBinary, tooLarge, hash
    }

    /// Tolerant: counts and flags default to zero and false.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        oldPath = try container.decodeIfPresent(String.self, forKey: .oldPath)
        status = try container.decodeIfPresent(DiffFileStatus.self, forKey: .status) ?? .modified
        additions = try container.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
        isBinary = try container.decodeIfPresent(Bool.self, forKey: .isBinary) ?? false
        tooLarge = try container.decodeIfPresent(Bool.self, forKey: .tooLarge) ?? false
        hash = try container.decode(String.self, forKey: .hash)
    }
}

/// A session's changed files as of `revision` (a per-session counter that only grows while the daemon runs).
public struct DiffSummary: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var revision: UInt64
    /// What the diff is against: the short merge-base id for a worktree, "HEAD" for a root session.
    public var base: String?
    public var files: [DiffFileSummary]
    /// The daemon cut the list at its file cap.
    public var truncated: Bool

    public init(sessionID: SessionID, revision: UInt64, base: String?, files: [DiffFileSummary], truncated: Bool) {
        self.sessionID = sessionID
        self.revision = revision
        self.base = base
        self.files = files
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey { case sessionID, revision, base, files, truncated }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        revision = try container.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        base = try container.decodeIfPresent(String.self, forKey: .base)
        files = try container.decodeIfPresent([DiffFileSummary].self, forKey: .files) ?? []
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }

    /// Same base, files and truncation, ignoring `revision`: whether anything a person could see changed.
    public func sameContent(as other: DiffSummary) -> Bool {
        base == other.base && files == other.files && truncated == other.truncated
    }
}

public struct DiffHunkLine: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case context, added, removed

        /// Tolerant: a kind from a newer peer decodes as `context`.
        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .context
        }
    }

    public var kind: Kind
    /// Line number in the old file; nil for an added line.
    public var oldNumber: Int?
    /// Line number in the new file; nil for a removed line.
    public var newNumber: Int?
    public var text: String

    public init(kind: Kind, oldNumber: Int?, newNumber: Int?, text: String) {
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.text = text
    }
}

public struct DiffHunk: Codable, Hashable, Sendable {
    /// The `@@ -a,b +c,d @@ section` line.
    public var header: String
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var lines: [DiffHunkLine]

    public init(header: String, oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, lines: [DiffHunkLine]) {
        self.header = header
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.lines = lines
    }
}

/// One file's diff, parsed by the daemon.
public struct DiffFile: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    public var hash: String
    public var isBinary: Bool
    public var tooLarge: Bool
    public var hunks: [DiffHunk]

    public init(sessionID: SessionID, path: String, hash: String, isBinary: Bool, tooLarge: Bool, hunks: [DiffHunk]) {
        self.sessionID = sessionID
        self.path = path
        self.hash = hash
        self.isBinary = isBinary
        self.tooLarge = tooLarge
        self.hunks = hunks
    }
}

/// Which side of a changed file `diff.blob` reads. Added in 165 (#1153).
public enum DiffBlobSide: String, Codable, Hashable, Sendable {
    /// The file at the diff's base (`oldPath` for a rename).
    case base
    /// The file in the workspace now.
    case current
}

/// `diff.blob`: one side of a file in the session's diff summary. A side the file has none of (an added file's base, a
/// deleted file's current) is `notFound`. Strict: an unknown `side` fails the request. Added in 165 (#1153).
public struct DiffBlobParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    public var side: DiffBlobSide
    /// True: answer the size only, no bytes (a binary row's size change). Omitted when false.
    public var sizeOnly: Bool?

    public init(sessionID: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool = false) {
        self.sessionID = sessionID
        self.path = path
        self.side = side
        self.sizeOnly = sizeOnly ? true : nil
    }
}

/// `diff.blob`'s answer: the side's size, and its bytes unless it is over `maxBytes` or the request was `sizeOnly`.
/// Added in 165 (#1153).
public struct DiffBlob: Codable, Hashable, Sendable {
    /// Largest side whose bytes are sent (its base64 in JSON fits a frame, as `AttachmentLimits.maxReadBytes`).
    public static let maxBytes: Int64 = AttachmentLimits.maxReadBytes

    public var sessionID: SessionID
    public var path: String
    public var side: DiffBlobSide
    public var size: Int64
    /// Nil: over `maxBytes` or not asked for.
    public var data: Data?

    public init(sessionID: SessionID, path: String, side: DiffBlobSide, size: Int64, data: Data?) {
        self.sessionID = sessionID
        self.path = path
        self.side = side
        self.size = size
        self.data = data
    }

    private enum CodingKeys: String, CodingKey { case sessionID, path, side, size, data }

    /// Tolerant: a malformed or missing `data` decodes as nil, a missing `size` as the data's length.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        path = try container.decode(String.self, forKey: .path)
        side = try container.decode(DiffBlobSide.self, forKey: .side)
        data = (try? container.decodeIfPresent(Data.self, forKey: .data)) ?? nil
        size = (try? container.decodeIfPresent(Int64.self, forKey: .size)) ?? Int64(data?.count ?? 0)
    }
}
