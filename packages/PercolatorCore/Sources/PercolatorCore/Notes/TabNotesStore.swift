import CryptoKit
import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// Unsent notes of one kind of tab on disk (#1644): a `table` row per tab and its pictures as files, `<root>/<tab>/<hash>`
/// (0600, dirs 0700). Synchronous: called on `TabNotesService`'s own queue.
struct TabNotesStore<Tag>: Sendable {
    typealias ID = QualifiedID<Tag>

    struct Picture: Codable, Hashable, Sendable {
        /// SHA-256 of the bytes: the file's name, so two notes on one view share a file.
        var hash: String
        /// `image/png` or `image/jpeg`.
        var type: String
    }

    struct Entry: Codable, Hashable, Sendable {
        var note: PromptNote
        /// Nil: the note goes out without a picture.
        var picture: Picture?
    }

    struct Tab: Hashable, Sendable {
        var session: SessionID
        var entries: [Entry]
    }

    private struct Row: Codable {
        var notes: [Lossy]
    }

    /// One unreadable note never costs the others.
    private struct Lossy: Codable {
        var entry: Entry?
        init(entry: Entry) { self.entry = entry }
        init(from decoder: any Decoder) { entry = try? Entry(from: decoder) }
        func encode(to encoder: any Encoder) throws { try entry?.encode(to: encoder) }
    }

    private var logger: Logger { Logger(subsystem: "dev.percolator.daemon", category: "tab-notes") }
    static var maxReadBytes: Int { 4 * 1024 * 1024 }

    let table: NoteTable
    let database: DaemonDatabase?
    let root: URL

    /// Throws when the rows can't be read (then nothing on disk may be swept or replaced). An unreadable row stays in place,
    /// its tab named in `unreadable`.
    func load() throws -> (tabs: [ID: Tab], unreadable: Set<ID>) {
        guard let database else { return ([:], []) }
        var tabs: [ID: Tab] = [:]
        var unreadable: Set<ID> = []
        for row in try database.read({ try $0.notes(in: table) }) {
            guard let id = ID(string: row.tabID) else { continue }
            guard let session = SessionID(string: row.sessionID), row.json.count <= Self.maxReadBytes,
                  let decoded = try? PercolatorJSON.decoder().decode(Row.self, from: row.json) else {
                logger.error("Skipped unreadable notes of \(table.rawValue, privacy: .public) \(row.tabID, privacy: .public)")
                unreadable.insert(id)
                continue
            }
            tabs[id] = Tab(session: session, entries: Array(decoded.notes.compactMap(\.entry).prefix(PromptNotes.maxNotes)))
        }
        return (tabs, unreadable)
    }

    func save(_ tab: Tab, of id: ID) throws {
        guard let database else { return }
        guard !tab.entries.isEmpty else { return try database.write { try $0.deleteNotes(in: table, tabID: id.description) } }
        let json = try PercolatorJSON.encoder().encode(Row(notes: tab.entries.map(Lossy.init)))
        try database.write { try $0.upsertNotes(in: table, tabID: id.description, sessionID: tab.session.description, json: json) }
    }

    func remove(_ id: ID) {
        do { try database?.write { try $0.deleteNotes(in: table, tabID: id.description) } } catch {
            logger.error("Couldn't remove the notes of \(id.description, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        keepPictures([], of: id)
    }

    // MARK: Pictures

    private func directory(_ id: ID) -> URL? {
        guard PercolatorPaths.isSafeFileName(id.local) else { return nil }
        return root.appending(path: id.local, directoryHint: .isDirectory)
    }

    func writePicture(_ data: Data, type: String, of id: ID) throws -> Picture {
        guard let directory = directory(id) else { throw ProtocolError(code: .invalidRequest, message: "No notes for tab \(id)") }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = directory.appending(path: hash, directoryHint: .notDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !manager.fileExists(atPath: file.path) {
            try data.write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return Picture(hash: hash, type: type)
    }

    /// Nil: gone from disk, or a row naming no hash of ours.
    func picture(_ picture: Picture, of id: ID) -> Data? {
        guard AttachmentID(rawValue: picture.hash) != nil, let directory = directory(id) else { return nil }
        return try? Data(contentsOf: directory.appending(path: picture.hash, directoryHint: .notDirectory))
    }

    /// Removes the tab's picture files not in `hashes`; its folder too when none is left.
    func keepPictures(_ hashes: Set<String>, of id: ID) {
        guard let directory = directory(id) else { return }
        let manager = FileManager.default
        guard !hashes.isEmpty else {
            try? manager.removeItem(at: directory)
            return
        }
        for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] where !hashes.contains(name) {
            try? manager.removeItem(at: directory.appending(path: name))
        }
    }

    /// Removes the folders of tabs without notes. Only after a `load` that worked.
    func sweep(keeping tabs: Set<ID>) {
        guard database != nil else { return }
        let kept = Set(tabs.map(\.local))
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: root.path)) ?? [] where !kept.contains(name) {
            try? manager.removeItem(at: root.appending(path: name))
        }
    }
}
