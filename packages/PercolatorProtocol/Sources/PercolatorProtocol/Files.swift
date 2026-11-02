import Foundation

/// `files.list` / `files.read`: one workspace path of a session. `path` is workspace-relative (`""` = the workspace
/// root); the daemon refuses one that leaves the workspace (`outsideWorkspace`). Added in 48 (#226).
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
    /// Anything else: not UTF-8, a NUL in its first 8 KiB, an image over `maxImageBytes`, or not a regular file.
    case binary(size: Int64)

    public static let maxTextBytes = 1 << 20
    public static let maxImageBytes = 8 << 20

    public var size: Int64 {
        switch self {
        case .text(_, _, let size), .image(_, _, let size), .binary(let size): size
        }
    }
}

extension FileContent: Codable {
    private enum CodingKeys: String, CodingKey { case kind, text, truncated, data, type, size }

    /// Tolerant: a kind from a newer peer decodes as `.binary`.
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
