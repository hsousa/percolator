import Foundation

// Editing files (ADR 0038, #1168): daemon-owned buffers, client ops against a base revision, applied ops pushed to every
// connection holding the buffer. Added in 167.

/// Editor limits.
public enum EditorLimits {
    /// Largest file (UTF-8 bytes, BOM excluded) a buffer holds; larger files stay read-only previews, and an edit that would
    /// grow the buffer past it is refused.
    public static let maxBytes = 4 << 20
    /// Buffers one connection may hold at once; past it `editor.open` is `invalidRequest`.
    public static let maxPerConnection = 32
}

/// `editor.open`: a file in the session's read scope (ADR 0004: workspace-relative, absolute or `~/…`).
public struct EditorOpenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    /// The person chose "Edit anyway" for a file outside the workspace. Only `true` is sent.
    public var unlock: Bool?

    public init(sessionID: SessionID, path: String, unlock: Bool? = nil) {
        self.sessionID = sessionID
        self.path = path
        self.unlock = unlock == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case sessionID, path, unlock }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        path = try container.decode(String.self, forKey: .path)
        // Strict: a malformed unlock never reads as granted.
        unlock = try container.decodeIfPresent(Bool.self, forKey: .unlock) == true ? true : nil
    }
}

/// Why a file can't be edited. Unknown values from a newer peer decode `.unknown`.
public enum EditorReadOnlyReason: String, Codable, Hashable, Sendable {
    /// Over `EditorLimits.maxBytes`.
    case tooLarge
    /// A NUL byte in the file.
    case binary
    /// Not valid UTF-8.
    case notUTF8
    /// The daemon can't write the file.
    case noWritePermission
    /// Outside the workspace; `editor.open` with `unlock` makes it editable.
    case outsideWorkspace
    /// Deleted (or replaced by something that isn't a regular file) while open; nothing recreates it.
    case deleted
    case unknown

    public init(from decoder: any Decoder) throws {
        self = EditorReadOnlyReason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// The file's most common line ending, the one a client uses for new lines. Unknown decodes `.lf`.
public enum EditorLineEnding: String, Codable, Hashable, Sendable {
    case lf, crlf, cr

    public init(from decoder: any Decoder) throws {
        self = EditorLineEnding(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .lf
    }

    public var text: String {
        switch self {
        case .lf: "\n"
        case .crlf: "\r\n"
        case .cr: "\r"
        }
    }
}

/// An open buffer as one client sees it at `revision`.
public struct EditorBuffer: Codable, Hashable, Sendable {
    public var bufferID: String
    /// Changes when the daemon loads the file afresh (restart, buffer dropped and reopened): a client holding another
    /// epoch diffs its text against this buffer and resends the difference.
    public var epoch: String
    public var revision: Int
    /// The file's text without its BOM, every line ending as on disk.
    public var text: String
    /// The author id the daemon gives this connection's ops (`EditorOps.author`).
    public var author: TextAuthor
    public var lineEnding: EditorLineEnding
    /// The file starts with a UTF-8 BOM (kept on save). Only `true` is sent.
    public var bom: Bool?
    /// The newest revision known to be on disk (`EditorSaved.revision`, 169, #1204). Nil: the daemon doesn't report saves.
    public var savedRevision: Int?
    /// Why the last write failed (`EditorSaved.failure`); nil when it didn't.
    public var saveFailure: String?

    public init(
        bufferID: String, epoch: String, revision: Int, text: String, author: TextAuthor, lineEnding: EditorLineEnding, bom: Bool? = nil,
        savedRevision: Int? = nil, saveFailure: String? = nil
    ) {
        self.bufferID = bufferID
        self.epoch = epoch
        self.revision = revision
        self.text = text
        self.author = author
        self.lineEnding = lineEnding
        self.bom = bom == true ? true : nil
        self.savedRevision = savedRevision.flatMap { $0 >= 0 ? $0 : nil }
        self.saveFailure = EditorSaved.failure(saveFailure)
    }

    private enum CodingKeys: String, CodingKey { case bufferID, epoch, revision, text, author, lineEnding, bom, savedRevision, saveFailure }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bufferID = try container.decode(String.self, forKey: .bufferID)
        epoch = try container.decode(String.self, forKey: .epoch)
        revision = try container.decode(Int.self, forKey: .revision)
        text = try container.decode(String.self, forKey: .text)
        author = try container.decode(TextAuthor.self, forKey: .author)
        lineEnding = (try? container.decodeIfPresent(EditorLineEnding.self, forKey: .lineEnding)) ?? .lf
        bom = (try? container.decodeIfPresent(Bool.self, forKey: .bom)) == true ? true : nil
        savedRevision = (try? container.decodeIfPresent(Int.self, forKey: .savedRevision)).flatMap { $0 >= 0 ? $0 : nil }
        saveFailure = EditorSaved.failure(try? container.decodeIfPresent(String.self, forKey: .saveFailure))
    }
}

/// `editor.open`'s answer (`editorOpened`). `buffer` nil: the file can't be held (too large, binary, not UTF-8): the
/// client keeps a read-only preview. `editable` false with a buffer: it follows the file, edits are refused.
public struct EditorOpened: Codable, Hashable, Sendable {
    public var editable: Bool
    public var reason: EditorReadOnlyReason?
    public var buffer: EditorBuffer?

    public init(editable: Bool, reason: EditorReadOnlyReason? = nil, buffer: EditorBuffer?) {
        self.editable = editable
        self.reason = reason
        self.buffer = buffer
    }
}

/// `editor.edit`: ops authored against the buffer at `baseRevision` of `epoch`. Answered `editorEdited`; the applied ops
/// also reach every holder, this connection included, as `editor.ops`.
public struct EditorEditParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var bufferID: String
    public var epoch: String
    public var baseRevision: Int
    public var ops: [TextOp]

    public init(sessionID: SessionID, bufferID: String, epoch: String, baseRevision: Int, ops: [TextOp]) {
        self.sessionID = sessionID
        self.bufferID = bufferID
        self.epoch = epoch
        self.baseRevision = baseRevision
        self.ops = ops
    }
}

/// `editor.edit`'s answer: the revision the edit became.
public struct EditorEdited: Codable, Hashable, Sendable {
    public var revision: Int

    public init(revision: Int) {
        self.revision = revision
    }
}

/// `editor.close`: lets go of a buffer this connection holds. Answered `.accepted` once the last holder's autosave landed.
public struct EditorBufferTarget: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var bufferID: String

    public init(sessionID: SessionID, bufferID: String) {
        self.sessionID = sessionID
        self.bufferID = bufferID
    }
}

/// Pushed (`editor.ops` envelope) to every connection holding the buffer, in revision order: `ops` turned the buffer at
/// `revision - 1` into `revision`. `author` is a holder's (`EditorBuffer.author`) or `TextAuthor.disk`.
public struct EditorOps: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var bufferID: String
    public var epoch: String
    public var revision: Int
    public var ops: [TextOp]
    public var author: TextAuthor

    public init(sessionID: SessionID, bufferID: String, epoch: String, revision: Int, ops: [TextOp], author: TextAuthor) {
        self.sessionID = sessionID
        self.bufferID = bufferID
        self.epoch = epoch
        self.revision = revision
        self.ops = ops
        self.author = author
    }
}

/// Pushed (`editor.state` envelope) when a held buffer's editability changes, or it ends for this connection (`closed`:
/// session archived or removed, daemon stopping, this connection fell too far behind). After `closed` the client reopens
/// to keep editing.
public struct EditorState: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var bufferID: String
    public var epoch: String
    public var editable: Bool
    public var reason: EditorReadOnlyReason?
    /// Only `true` is sent.
    public var closed: Bool?

    public init(
        sessionID: SessionID, bufferID: String, epoch: String, editable: Bool, reason: EditorReadOnlyReason? = nil, closed: Bool? = nil
    ) {
        self.sessionID = sessionID
        self.bufferID = bufferID
        self.epoch = epoch
        self.editable = editable
        self.reason = reason
        self.closed = closed == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case sessionID, bufferID, epoch, editable, reason, closed }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        bufferID = try container.decode(String.self, forKey: .bufferID)
        epoch = try container.decode(String.self, forKey: .epoch)
        editable = try container.decode(Bool.self, forKey: .editable)
        reason = try? container.decodeIfPresent(EditorReadOnlyReason.self, forKey: .reason)
        closed = (try? container.decodeIfPresent(Bool.self, forKey: .closed)) == true ? true : nil
    }
}

/// Pushed (`editor.saved` envelope, 169, #1204) to every connection holding the buffer when its autosave outcome changes:
/// after a write lands or fails, or a disk read leaves the text equal to the file. Rides the holder's stream in order with
/// `editor.ops`, so `revision` never runs ahead of the ops a client has seen.
public struct EditorSaved: Codable, Hashable, Sendable {
    /// Daemon-worded reasons are cut here (display only).
    public static let maxFailureBytes = 256

    public var sessionID: SessionID
    public var bufferID: String
    public var epoch: String
    /// The newest revision known to be on disk.
    public var revision: Int
    /// Why the last write failed (daemon-worded, lower case: "the disk is full"); nil once a write lands.
    public var failure: String?

    public init(sessionID: SessionID, bufferID: String, epoch: String, revision: Int, failure: String? = nil) {
        self.sessionID = sessionID
        self.bufferID = bufferID
        self.epoch = epoch
        self.revision = revision
        self.failure = Self.failure(failure)
    }

    private enum CodingKeys: String, CodingKey { case sessionID, bufferID, epoch, revision, failure }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        bufferID = try container.decode(String.self, forKey: .bufferID)
        epoch = try container.decode(String.self, forKey: .epoch)
        revision = try container.decode(Int.self, forKey: .revision)
        failure = Self.failure(try? container.decodeIfPresent(String.self, forKey: .failure))
    }

    /// Empty -> nil; longer than `maxFailureBytes` cut at a character.
    static func failure(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard raw.utf8.count > maxFailureBytes else { return raw }
        var cut = ""
        for character in raw {
            guard cut.utf8.count + String(character).utf8.count <= maxFailureBytes else { break }
            cut.append(character)
        }
        return cut
    }
}

/// `editor.saveCopy` (170, #1175): writes the held buffer's text (its BOM kept) to `path`, a new file in the workspace
/// (workspace-relative; anything leaving it is `outsideWorkspace`). An existing path is `fileExists` unless `replace`
/// (the person confirmed), which overwrites a regular file in place. Answered `.accepted`; person-only.
public struct EditorSaveCopyParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var bufferID: String
    public var path: String
    /// Overwrite an existing file at `path`. Only `true` is sent.
    public var replace: Bool?

    public init(sessionID: SessionID, bufferID: String, path: String, replace: Bool? = nil) {
        self.sessionID = sessionID
        self.bufferID = bufferID
        self.path = path
        self.replace = replace == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case sessionID, bufferID, path, replace }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        bufferID = try container.decode(String.self, forKey: .bufferID)
        path = try container.decode(String.self, forKey: .path)
        // Strict: a malformed replace never reads as confirmed.
        replace = try container.decodeIfPresent(Bool.self, forKey: .replace) == true ? true : nil
    }
}
