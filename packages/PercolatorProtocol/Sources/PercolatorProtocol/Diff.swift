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

/// What a live diff covers (#1154). Nil on the wire = `session`. Strict in requests: an unknown value fails them.
public enum DiffScope: String, Codable, Hashable, Sendable {
    /// Since the session started: committed and uncommitted work. A worktree's merge-base with its base ref; a root
    /// session's recorded start (`Session.startHead`), else `HEAD`.
    case session
    /// The working tree against `HEAD`.
    case uncommitted
}

/// Which diff a file or blob read comes from (#1154): a live scope, or one commit of the session's list. Not on the wire
/// itself: requests carry it as `scope`/`commit`.
public enum DiffTarget: Hashable, Sendable {
    case live(DiffScope)
    case commit(String)

    /// A request's `scope`/`commit` (the decoder refuses both together).
    public init(scope: DiffScope?, commit: String?) {
        self = commit.map(DiffTarget.commit) ?? .live(scope ?? .session)
    }

    /// The request's `scope`: nil for the default `session` and for a commit.
    public var scope: DiffScope? {
        if case .live(let scope) = self, scope != .session { scope } else { nil }
    }

    /// The request's `commit`.
    public var commit: String? {
        if case .commit(let sha) = self { sha } else { nil }
    }
}

/// One commit made since the session's base (#1154): newest first in `DiffSummary.commits`.
public struct DiffCommit: Codable, Hashable, Sendable, Identifiable {
    /// Most commits a summary lists; `DiffSummary.commitsTruncated` says there were more.
    public static let maxListed = 50

    /// The full commit id (`isValidSHA`).
    public var sha: String
    /// The first line of its message, daemon-cleaned (`DeviceName.cleaned`).
    public var subject: String

    public var id: String { sha }

    public init(sha: String, subject: String) {
        self.sha = sha
        self.subject = subject
    }

    /// A full lowercase commit id: 40 hex digits (SHA-1) or 64 (SHA-256 repositories). Nothing else names a commit on the
    /// wire, so no revision syntax (`HEAD~1`, `a..b`, an option) can reach git through it.
    public static func isValidSHA(_ sha: String) -> Bool {
        (sha.utf8.count == 40 || sha.utf8.count == 64) && sha.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    private enum CodingKeys: String, CodingKey { case sha, subject }

    /// Fails on a sha `isValidSHA` refuses (the summary drops that entry); a missing subject is empty.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sha = try container.decode(String.self, forKey: .sha)
        guard Self.isValidSHA(sha) else {
            throw DecodingError.dataCorruptedError(forKey: .sha, in: container, debugDescription: "Not a commit id")
        }
        subject = (try? container.decodeIfPresent(String.self, forKey: .subject)) ?? ""
    }
}

/// A session's changed files as of `revision` (a per-session counter that only grows while the daemon runs).
public struct DiffSummary: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var revision: UInt64
    /// What the diff is against: a short commit id, "HEAD", or "empty" (no commits yet).
    public var base: String?
    public var files: [DiffFileSummary]
    /// The daemon cut the list at its file cap.
    public var truncated: Bool
    /// The live scope this summary is of; nil = `session` (and every `diff.commit` answer). Added in 166 (#1154).
    public var scope: DiffScope?
    /// Set on a `diff.commit` answer: the commit whose changes these are (against its first parent). Added in 166.
    public var commit: String?
    /// The commits since the session's base, newest first, at most `DiffCommit.maxListed`; nil = none (and on a commit's
    /// own summary). Malformed entries are dropped. Added in 166.
    public var commits: [DiffCommit]?
    /// More commits than `commits` lists; only `true` is sent. Added in 166.
    public var commitsTruncated: Bool?

    public init(
        sessionID: SessionID, revision: UInt64, base: String?, files: [DiffFileSummary], truncated: Bool, scope: DiffScope? = nil,
        commit: String? = nil, commits: [DiffCommit]? = nil, commitsTruncated: Bool = false
    ) {
        self.sessionID = sessionID
        self.revision = revision
        self.base = base
        self.files = files
        self.truncated = truncated
        self.scope = scope
        self.commit = commit
        self.commits = commits.flatMap { $0.isEmpty ? nil : $0 }
        self.commitsTruncated = commitsTruncated ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case sessionID, revision, base, files, truncated, scope, commit, commits, commitsTruncated }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        revision = try container.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        base = try container.decodeIfPresent(String.self, forKey: .base)
        files = try container.decodeIfPresent([DiffFileSummary].self, forKey: .files) ?? []
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        scope = (try? container.decodeIfPresent(DiffScope.self, forKey: .scope)) ?? nil
        commit = ((try? container.decodeIfPresent(String.self, forKey: .commit)) ?? nil).flatMap { DiffCommit.isValidSHA($0) ? $0 : nil }
        let listed = ((try? container.decodeIfPresent([LossyDiffCommit].self, forKey: .commits)) ?? nil)?.compactMap(\.value)
        commits = listed.flatMap { $0.isEmpty ? nil : $0 }
        commitsTruncated = (try? container.decodeIfPresent(Bool.self, forKey: .commitsTruncated)) == true ? true : nil
    }

    /// Same base, files, truncation and commits, ignoring `revision`: whether anything a person could see changed.
    public func sameContent(as other: DiffSummary) -> Bool {
        base == other.base && files == other.files && truncated == other.truncated && commits == other.commits
            && commitsTruncated == other.commitsTruncated
    }
}

/// One `commits` entry that may not decode.
private struct LossyDiffCommit: Decodable {
    let value: DiffCommit?

    init(from decoder: any Decoder) throws {
        value = try? DiffCommit(from: decoder)
    }
}

/// `diff.subscribe` / `diff.unsubscribe`: a session's live diff in one scope (nil = `session`). Same JSON as a
/// `SessionTarget` when the scope is nil. Strict: an unknown scope fails the request. Scope added in 166 (#1154).
public struct DiffSubscribeParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var scope: DiffScope?

    public init(sessionID: SessionID, scope: DiffScope? = nil) {
        self.sessionID = sessionID
        self.scope = scope
    }
}

/// `diff.commit`: one commit from the session's `commits` list, as a summary of its changes against its first parent (the
/// empty tree for a root commit). A sha not in that list is `notFound`. Strict: a sha `DiffCommit.isValidSHA` refuses
/// fails the request. Added in 166 (#1154). Result: `.diffSummary`.
public struct DiffCommitParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var sha: String

    public init(sessionID: SessionID, sha: String) {
        self.sessionID = sessionID
        self.sha = sha
    }

    private enum CodingKeys: String, CodingKey { case sessionID, sha }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        sha = try container.decode(String.self, forKey: .sha)
        guard DiffCommit.isValidSHA(sha) else {
            throw DecodingError.dataCorruptedError(forKey: .sha, in: container, debugDescription: "Not a commit id")
        }
    }
}

extension KeyedDecodingContainer {
    /// A request's optional `commit` (#1154): absent is nil, anything `DiffCommit.isValidSHA` refuses fails the request.
    func decodeDiffCommit(forKey key: Key) throws -> String? {
        guard let sha = try decodeIfPresent(String.self, forKey: key) else { return nil }
        guard DiffCommit.isValidSHA(sha) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Not a commit id")
        }
        return sha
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
    /// The file in the workspace now (in a commit's diff: the file in that commit).
    case current
}

/// `diff.blob`: one side of a file in the session's diff summary. A side the file has none of (an added file's base, a
/// deleted file's current) is `notFound`. Strict: an unknown `side` fails the request. Added in 165 (#1153).
/// `scope`/`commit` (166, #1154): which diff, as `DiffFileParams`.
public struct DiffBlobParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    public var side: DiffBlobSide
    /// True: answer the size only, no bytes (a binary row's size change). Omitted when false.
    public var sizeOnly: Bool?
    public var scope: DiffScope?
    public var commit: String?

    public init(
        sessionID: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool = false, scope: DiffScope? = nil, commit: String? = nil
    ) {
        self.scope = scope
        self.commit = commit
        self.sessionID = sessionID
        self.path = path
        self.side = side
        self.sizeOnly = sizeOnly ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case sessionID, path, side, sizeOnly, scope, commit }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        path = try container.decode(String.self, forKey: .path)
        side = try container.decode(DiffBlobSide.self, forKey: .side)
        sizeOnly = try container.decodeIfPresent(Bool.self, forKey: .sizeOnly)
        scope = try container.decodeIfPresent(DiffScope.self, forKey: .scope)
        commit = try container.decodeDiffCommit(forKey: .commit)
        guard scope == nil || commit == nil else {
            throw DecodingError.dataCorruptedError(forKey: .commit, in: container, debugDescription: "A scope or a commit, not both")
        }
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
