import Foundation
import PercolatorProtocol
import UniformTypeIdentifiers

/// One line of an agent's `index.json`.
struct AttachmentIndexEntry: Codable, Hashable, Sendable {
    var id: AttachmentID
    var name: String
    var kind: AttachmentKind
    var mimeType: String
    var size: Int64
    var uploadedAt: Date
    var sentAt: Date?
    /// Hashes of the bytes a provider sent in place of the stored file (a converted or downscaled image): a transcript holds
    /// those, so a rebuild finds this entry through them. Capped at `maxSentHashes`; nil when none.
    var sentHashes: [AttachmentID]?

    static let maxSentHashes = 8

    var info: AttachmentInfo { AttachmentInfo(id: id, name: name, kind: kind, mimeType: mimeType, size: size) }

    init(id: AttachmentID, name: String, kind: AttachmentKind, mimeType: String, size: Int64, uploadedAt: Date, sentAt: Date?, sentHashes: [AttachmentID]? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.size = size
        self.uploadedAt = uploadedAt
        self.sentAt = sentAt
        self.sentHashes = sentHashes
    }
}

extension AttachmentIndexEntry {
    enum CodingKeys: String, CodingKey { case id, name, kind, mimeType, size, uploadedAt, sentAt, sentHashes }

    /// `sentHashes` is optional and read leniently: a malformed value loses only the aliases, never the entry.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container.decodeIfPresent([String].self, forKey: .sentHashes)) ?? nil
        self.init(
            id: try container.decode(AttachmentID.self, forKey: .id), name: try container.decode(String.self, forKey: .name),
            kind: try container.decode(AttachmentKind.self, forKey: .kind), mimeType: try container.decode(String.self, forKey: .mimeType),
            size: try container.decode(Int64.self, forKey: .size), uploadedAt: try container.decode(Date.self, forKey: .uploadedAt),
            sentAt: try container.decodeIfPresent(Date.self, forKey: .sentAt),
            sentHashes: raw?.compactMap { AttachmentID(rawValue: $0) }.suffix(Self.maxSentHashes).map { $0 }
        )
    }
}

/// `<agent dir>/index.json`: a JSON array, rewritten whole (0600, temp + rename).
enum AttachmentIndex {
    static let fileName = "index.json"
    static let corruptFileName = "index.json.corrupt"
    static let maxReadBytes = 4 << 20

    /// What `load` found. `missing` is empty only when no `<sha>` directory exists; with files on disk, and for a file that
    /// can't be trusted (`unreadable`), the store rebuilds from disk (an empty answer would make the sweep delete every file).
    enum Contents {
        case entries([AttachmentID: AttachmentIndexEntry])
        case missing
        case unreadable
    }

    /// Size and mtime of `index.json` (nil when absent): changes whenever the file does.
    struct Signature: Equatable, Sendable {
        var modified: Date?
        var size: Int
    }

    private struct Lossy: Decodable {
        let entry: AttachmentIndexEntry?
        init(from decoder: any Decoder) { entry = try? AttachmentIndexEntry(from: decoder) }
    }

    static func signature(of directory: URL) -> Signature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appending(path: fileName).path) else { return nil }
        return Signature(modified: attributes[.modificationDate] as? Date, size: (attributes[.size] as? NSNumber)?.intValue ?? 0)
    }

    /// Entries keyed by id. Missing file → empty. Oversized, unreadable or not a JSON array → `unreadable`. Dropped: entries
    /// that fail to decode and entries whose name is not already sanitised (never written by the daemon; could point
    /// outside the store). First entry of an id wins. Whether the files exist is the caller's check.
    static func load(_ directory: URL) -> Contents {
        let url = directory.appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= maxReadBytes,
              let data = try? Data(contentsOf: url),
              let entries = try? PercolatorJSON.decoder().decode([Lossy].self, from: data) else { return .unreadable }
        var result: [AttachmentID: AttachmentIndexEntry] = [:]
        for entry in entries.compactMap(\.entry) where result[entry.id] == nil && AttachmentFile.sanitisedName(entry.name) == entry.name {
            result[entry.id] = entry
        }
        return .entries(result)
    }

    static func write(_ entries: [AttachmentID: AttachmentIndexEntry], to directory: URL) throws {
        let sorted = entries.values.sorted { ($0.uploadedAt, $0.id.rawValue) < ($1.uploadedAt, $1.id.rawValue) }
        try PrivateFile.write(try PercolatorJSON.encoder().encode(sorted), to: directory.appending(path: fileName))
    }

    static func file(_ id: AttachmentID, name: String, in directory: URL) -> URL {
        directory.appending(path: id.rawValue, directoryHint: .isDirectory).appending(path: name, directoryHint: .notDirectory)
    }

    /// Entries for the `<sha>/<name>` files on disk, all marked sent at `recoveredAt` (so no sweep takes them): the
    /// name is the file's own (when already sanitised), the MIME type is guessed from its extension, `uploadedAt` is its mtime.
    /// On the I/O queue (`BlockingIO`, to completion: a cancelled caller must never take a partial scan for the store):
    /// listing, stats and classifying (`AttachmentFile.kind` decodes images) all touch the disk.
    static func rebuild(_ directory: URL, recoveredAt: Date) async -> [AttachmentID: AttachmentIndexEntry] {
        await BlockingIO.runToCompletion { rebuildNow(directory, recoveredAt: recoveredAt) }
    }

    private static func rebuildNow(_ directory: URL, recoveredAt: Date) -> [AttachmentID: AttachmentIndexEntry] {
        let manager = FileManager.default
        var result: [AttachmentID: AttachmentIndexEntry] = [:]
        for child in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] {
            guard let id = AttachmentID(rawValue: child) else { continue }
            let shaDirectory = directory.appending(path: child, directoryHint: .isDirectory)
            for name in ((try? manager.contentsOfDirectory(atPath: shaDirectory.path)) ?? []).sorted() where AttachmentFile.sanitisedName(name) == name {
                let url = shaDirectory.appending(path: name, directoryHint: .notDirectory)
                guard let attributes = try? manager.attributesOfItem(atPath: url.path), attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? AttachmentFile.fallbackMimeType
                result[id] = AttachmentIndexEntry(
                    id: id, name: name, kind: AttachmentFile.kind(of: url), mimeType: AttachmentFile.sanitisedMimeType(mime),
                    size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                    uploadedAt: attributes[.modificationDate] as? Date ?? recoveredAt, sentAt: recoveredAt
                )
                break
            }
        }
        return result
    }
}
