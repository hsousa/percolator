import CryptoKit
import Foundation

/// SHA-256 of an attachment's bytes, 64 lowercase hex characters. Same bytes → same id → stored once per agent. Added in 53 (#130).
public struct AttachmentID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init?(rawValue: String) {
        guard rawValue.utf8.count == 64,
              rawValue.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        self.rawValue = rawValue
    }

    public init(digest: SHA256.Digest) {
        rawValue = digest.map { String(format: "%02x", $0) }.joined()
    }

    public init(hashing data: Data) {
        self.init(digest: SHA256.hash(data: data))
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let id = AttachmentID(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an attachment id")
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// `image` goes to the agent as native image input; `file` is stored and its absolute path goes in the prompt text.
public enum AttachmentKind: String, Codable, Hashable, Sendable, CaseIterable {
    case image, file

    /// Tolerant: a kind from a newer peer decodes as `file` (the agent reads it by path).
    public init(from decoder: any Decoder) throws {
        self = AttachmentKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .file
    }
}

/// Name, MIME type and size bounds (`AttachmentLimits`) are enforced by the daemon when it produces an info, not on decode.
public struct AttachmentInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: AttachmentID
    /// The original file name, sanitised by the daemon (no path separators, NUL or leading dots; ≤ `maxNameBytes`).
    public var name: String
    public var kind: AttachmentKind
    public var mimeType: String
    public var size: Int64

    public init(id: AttachmentID, name: String, kind: AttachmentKind, mimeType: String, size: Int64) {
        self.id = id
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.size = size
    }
}

/// One attachment of a prompt: `number` is the `#n` of its `[Image #n]`/`[File #n]` token.
public struct PromptAttachment: Codable, Hashable, Sendable {
    public var number: Int
    public var id: AttachmentID
    /// Filled by the daemon in `UserMessage`/`QueuedPrompt`/`QueueTaken` so clients can draw it; clients send nil (ignored).
    public var info: AttachmentInfo?

    public init(number: Int, id: AttachmentID, info: AttachmentInfo? = nil) {
        self.number = number
        self.id = id
        self.info = info
    }

    private enum CodingKeys: String, CodingKey { case number, id, info }

    /// A malformed or newer-shaped `info` decodes as nil (the entry keeps its number and id).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try container.decode(Int.self, forKey: .number)
        id = try container.decode(AttachmentID.self, forKey: .id)
        info = (try? container.decodeIfPresent(AttachmentInfo.self, forKey: .info)) ?? nil
    }
}

public enum AttachmentLimits {
    public static let maxFileBytes: Int64 = 512 << 20
    public static let maxPerPrompt = 20
    /// Most bytes one `UploadChunk` carries.
    public static let chunkBytes = 1 << 20
    /// Largest file `attachment.read` returns (its base64 in JSON must fit `FrameCodec.maxFrameLength`).
    public static let maxReadBytes: Int64 = 8 << 20
    public static let maxNameBytes = 255
    /// Longer MIME types are stored as `application/octet-stream`.
    public static let maxMimeTypeBytes = 127
}

/// `attachment.begin`: announce an upload of `size` bytes into `agentID`'s store.
public struct AttachmentBeginParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var name: String
    public var mimeType: String
    public var size: Int64
    /// Present = `agentID` is a pending core agent of that project (a client-minted UUID no agent of the project has yet,
    /// `session.create`'s `agentID`), not an existing agent. Added in 120 (#907, ADR 0021).
    public var projectID: ProjectID?

    public init(agentID: AgentID, name: String, mimeType: String, size: Int64, projectID: ProjectID? = nil) {
        self.agentID = agentID
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.projectID = projectID
    }
}

/// `attachment.movePending`: a draft that switched project moves its pending store dir. Refused while an upload into it is
/// open or the target exists. Added in 120 (#907).
public struct AttachmentMovePendingParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var fromProjectID: ProjectID
    public var toProjectID: ProjectID

    public init(agentID: AgentID, fromProjectID: ProjectID, toProjectID: ProjectID) {
        self.agentID = agentID
        self.fromProjectID = fromProjectID
        self.toProjectID = toProjectID
    }
}

/// `attachment.discardPending`: a draft dropped its pending files. Unknown id is no error; refused if an agent has it. Added in 120 (#907).
public struct AttachmentDiscardPendingParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var agentID: AgentID

    public init(projectID: ProjectID, agentID: AgentID) {
        self.projectID = projectID
        self.agentID = agentID
    }
}

/// `attachment.finish` / `attachment.cancel` params. `uploadID` is per connection.
public struct AttachmentUploadTarget: Codable, Hashable, Sendable {
    public var uploadID: UInt32
    public init(uploadID: UInt32) { self.uploadID = uploadID }
}

/// `attachment.begin`'s answer.
public struct AttachmentUpload: Codable, Hashable, Sendable {
    public var uploadID: UInt32
    public init(uploadID: UInt32) { self.uploadID = uploadID }
}

public struct AttachmentReadParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var id: AttachmentID

    public init(agentID: AgentID, id: AttachmentID) {
        self.agentID = agentID
        self.id = id
    }
}

/// `attachment.derive`: stored image `id` of `agentID` resized to `imageSize` (`ImageResizer`), committed as a new
/// attachment named like the source. A preset that leaves it as it is (`original`, already within, not a still) answers
/// the source's own info. Added in 82 (#271).
public struct AttachmentDeriveParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var id: AttachmentID
    public var imageSize: ImageSizePreset

    public init(agentID: AgentID, id: AttachmentID, imageSize: ImageSizePreset) {
        self.agentID = agentID
        self.id = id
        self.imageSize = imageSize
    }
}

/// `attachment.read`'s answer: the stored bytes (≤ `maxReadBytes`).
public struct AttachmentData: Codable, Hashable, Sendable {
    public var info: AttachmentInfo
    public var data: Data

    public init(info: AttachmentInfo, data: Data) {
        self.info = info
        self.data = data
    }
}

/// Binary payload of a `FrameKind.upload` frame, client to daemon only.
/// Layout: u32 big-endian upload ID, u64 big-endian offset, then ≤ `AttachmentLimits.chunkBytes` bytes.
public struct UploadChunk: Sendable, Equatable {
    public static let headerLength = 12

    public var uploadID: UInt32
    public var offset: UInt64
    public var bytes: Data

    public init(uploadID: UInt32, offset: UInt64, bytes: Data) {
        self.uploadID = uploadID
        self.offset = offset
        self.bytes = bytes
    }

    public func frame() -> Frame {
        var payload = Data(capacity: Self.headerLength + bytes.count)
        withUnsafeBytes(of: uploadID.bigEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: offset.bigEndian) { payload.append(contentsOf: $0) }
        payload.append(bytes)
        return Frame(kind: .upload, payload: payload)
    }

    /// nil unless `frame` is an upload frame with a full header and at most `chunkBytes` bytes after it.
    public init?(frame: Frame) {
        let payload = frame.payload
        guard frame.kind == .upload, payload.count >= Self.headerLength,
              payload.count - Self.headerLength <= AttachmentLimits.chunkBytes else { return nil }
        let start = payload.startIndex
        var uploadID: UInt32 = 0
        for index in start..<(start + 4) { uploadID = uploadID << 8 | UInt32(payload[index]) }
        var offset: UInt64 = 0
        for index in (start + 4)..<(start + Self.headerLength) { offset = offset << 8 | UInt64(payload[index]) }
        self.init(uploadID: uploadID, offset: offset, bytes: Data(payload[(start + Self.headerLength)...]))
    }
}

/// Decodes one element of a list, or nil, so one malformed entry never drops the others.
struct LossyElement<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: any Decoder) { value = try? Element(from: decoder) }
}

extension KeyedDecodingContainer {
    /// A list decoded entry by entry (bad entries dropped, at most `limit` kept); nil when absent or not a list.
    /// A prompt's attachments, tolerantly: bad entries, numbers <= 0 and repeats of a number (first wins) are dropped;
    /// at most `AttachmentLimits.maxPerPrompt` kept.
    func decodeLossyAttachments(forKey key: Key) -> [PromptAttachment]? {
        guard let all = decodeLossyList(PromptAttachment.self, forKey: key) else { return nil }
        var seen = Set<Int>()
        let kept = all.filter { $0.number > 0 && seen.insert($0.number).inserted }
        return Array(kept.prefix(AttachmentLimits.maxPerPrompt))
    }

    func decodeLossyList<Element: Decodable>(_ type: Element.Type, forKey key: Key, limit: Int = .max) -> [Element]? {
        guard let entries = (try? decodeIfPresent([LossyElement<Element>].self, forKey: key)) ?? nil else { return nil }
        return Array(entries.compactMap(\.value).prefix(limit))
    }
}
