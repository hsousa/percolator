import Foundation

/// `files.list` / `files.read`: one workspace path of a session. `path` is workspace-relative (`""` = the workspace
/// root); the daemon refuses one that leaves the workspace (`outsideWorkspace`). Added in 48 (#226). From 86 (#474,
/// ADR 0004) `files.read`, `files.readRange` and `files.watch` also take an absolute path (or `~/…`): inside the workspace,
/// or one the session's agents touched; anything else is `outsideWorkspace`.
public struct FilePathParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String

    public init(sessionID: SessionID, path: String) {
        self.sessionID = sessionID
        self.path = path
    }
}

/// `files.search`: file names matching `query` across the workspace. Added in 48 (#226).
public struct FileSearchParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var query: String

    public init(sessionID: SessionID, query: String) {
        self.sessionID = sessionID
        self.query = query
    }
}

/// One entry of a `files.list` answer: folders first, then the rest, each in Finder order; `.git` never listed.
/// Added in 48 (#226).
public struct FileEntry: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case file, dir, symlink

        /// Tolerant: a kind from a newer peer decodes as `.file` (a leaf).
        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .file
        }
    }

    public var name: String
    public var kind: Kind
    /// Files only, in bytes.
    public var size: Int64?
    /// Matched by the workspace's git ignore rules (always false outside git).
    public var ignored: Bool

    public init(name: String, kind: Kind, size: Int64? = nil, ignored: Bool = false) {
        self.name = name
        self.kind = kind
        self.size = size
        self.ignored = ignored
    }
}

/// `files.list`'s answer: the folder's first `maxEntries` entries in daemon order (folders first, then the rest, each in
/// Finder order). Capped so a huge folder still fits one frame. Added in 48 (#226).
public struct FileListing: Codable, Hashable, Sendable {
    /// ~250 000 entries would pass the 16 MiB frame; 20 000 stays far under it with long names.
    public static let maxEntries = 20_000

    public var entries: [FileEntry]
    /// True: the folder has more than the entries listed.
    public var truncated: Bool?

    public init(entries: [FileEntry], truncated: Bool? = nil) {
        self.entries = entries
        self.truncated = truncated
    }
}

/// `files.read`'s answer. Every case carries the file's full size. Added in 48 (#226).
public enum FileContent: Hashable, Sendable {
    /// UTF-8 text: the whole file, or its first `maxTextBytes` when `truncated`.
    case text(String, truncated: Bool, size: Int64)
    /// An image (png, jpeg, gif, webp, heic, svg, pdf) of at most `maxImageBytes`; `type` is its MIME type.
    case image(Data, type: String, size: Int64)
    /// An image or PDF over `maxImageBytes` but within `FileChunk.maxFileBytes`: read it with `files.readRange`. Added in
    /// 86 (#474).
    case oversized(type: String, size: Int64)
    /// Audio or video of any size, without bytes: play it from `files.readRange`. `type` is its MIME type; `version` is
    /// `FileChunk.version`, so an unchanged file reads equal. Added in 232 (#1572).
    case media(type: String, size: Int64, version: String)
    /// Anything else: not UTF-8, a NUL in its first 8 KiB, an image over `FileChunk.maxFileBytes`, or not a regular file.
    case binary(size: Int64)

    public static let maxTextBytes = 1 << 20
    public static let maxImageBytes = 8 << 20

    public var size: Int64 {
        switch self {
        case .text(_, _, let size), .image(_, _, let size), .oversized(_, let size), .media(_, let size, _), .binary(let size): size
        }
    }
}

extension FileContent: Codable {
    private enum CodingKeys: String, CodingKey { case kind, text, truncated, data, type, size, version }

    /// Tolerant: a kind from a newer peer (or an `oversized` or `media` without its fields) decodes as `.binary`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let size = try container.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        switch try container.decode(String.self, forKey: .kind) {
        case "text":
            self = .text(
                try container.decode(String.self, forKey: .text),
                truncated: try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false, size: size
            )
        case "image":
            self = .image(try container.decode(Data.self, forKey: .data), type: try container.decode(String.self, forKey: .type), size: size)
        case "oversized":
            if let type = try? container.decodeIfPresent(String.self, forKey: .type) {
                self = .oversized(type: type, size: size)
            } else {
                self = .binary(size: size)
            }
        case "media":
            if let type = try? container.decodeIfPresent(String.self, forKey: .type),
               let version = try? container.decodeIfPresent(String.self, forKey: .version) {
                self = .media(type: type, size: size, version: version)
            } else {
                self = .binary(size: size)
            }
        default:
            self = .binary(size: size)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .text(text, truncated, size):
            try container.encode("text", forKey: .kind)
            try container.encode(text, forKey: .text)
            try container.encode(truncated, forKey: .truncated)
            try container.encode(size, forKey: .size)
        case let .image(data, type, size):
            try container.encode("image", forKey: .kind)
            try container.encode(data, forKey: .data)
            try container.encode(type, forKey: .type)
            try container.encode(size, forKey: .size)
        case let .oversized(type, size):
            try container.encode("oversized", forKey: .kind)
            try container.encode(type, forKey: .type)
            try container.encode(size, forKey: .size)
        case let .media(type, size, version):
            try container.encode("media", forKey: .kind)
            try container.encode(type, forKey: .type)
            try container.encode(size, forKey: .size)
            try container.encode(version, forKey: .version)
        case let .binary(size):
            try container.encode("binary", forKey: .kind)
            try container.encode(size, forKey: .size)
        }
    }
}

/// `files.search`'s answer: workspace-relative file paths, best match first. Added in 48 (#226).
public struct FileSearchResult: Codable, Hashable, Sendable {
    public static let maxPaths = 500

    public var paths: [String]
    /// More than `maxPaths` files matched; only the first `maxPaths` are listed.
    public var truncated: Bool

    public init(paths: [String], truncated: Bool) {
        self.paths = paths
        self.truncated = truncated
    }
}

/// Pushed (`files` envelope) to connections that sent `files.subscribe`: folders whose listing may have changed.
/// Added in 48 (#226).
public struct FilesChanged: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    /// Workspace-relative folders (`""` = the root).
    public var dirs: [String]
    /// True: too much changed to list (or a batch was dropped); re-list every loaded folder.
    public var overflow: Bool?

    public init(sessionID: SessionID, dirs: [String], overflow: Bool? = nil) {
        self.sessionID = sessionID
        self.dirs = dirs
        self.overflow = overflow
    }
}

/// `files.readRange`: up to `length` bytes of a file from `offset`; the path rule is `files.read`'s. Added in 86 (#474).
public struct FileRangeParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    public var offset: Int
    /// 1...`FileChunk.maxLength`.
    public var length: Int

    public init(sessionID: SessionID, path: String, offset: Int, length: Int) {
        self.sessionID = sessionID
        self.path = path
        self.offset = offset
        self.length = length
    }
}

/// `files.readRange`'s answer. Added in 86 (#474).
public struct FileChunk: Codable, Hashable, Sendable {
    /// Largest `length` a request may ask for (the base64 answer stays well under the frame).
    public static let maxLength = 4 << 20
    /// Files over this are refused (`fileTooLarge`), except audio and video (232, #1572): a player reads parts of them.
    public static let maxFileBytes = 64 << 20

    /// At most `length` bytes; fewer at the end of the file, none at or past it.
    public var data: Data
    /// The file's size when this chunk was read.
    public var total: Int64
    /// Opaque: differs when the file was replaced or changed between two chunks, so the reader starts over.
    public var version: String

    public init(data: Data, total: Int64, version: String) {
        self.data = data
        self.total = total
        self.version = version
    }
}

/// What happened to a followed file. Added in 86 (#474).
public enum FileChange: String, Codable, Hashable, Sendable {
    case modified, deleted, created

    /// Tolerant: a change from a newer peer decodes as `.modified` (the reader reads again).
    public init(from decoder: any Decoder) throws {
        self = FileChange(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .modified
    }
}

/// Pushed (`file` envelope) to a connection that sent `files.watch` for `path` (echoed as sent). Added in 86 (#474).
public struct FileChanged: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    public var change: FileChange

    public init(sessionID: SessionID, path: String, change: FileChange) {
        self.sessionID = sessionID
        self.path = path
        self.change = change
    }
}

/// `files.watch` limits. Added in 86 (#474).
public enum FileWatchLimits {
    /// Files one connection may follow at once; past it `files.watch` is `invalidRequest`.
    public static let maxPerConnection = 32
}
