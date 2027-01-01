import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// What a removed project's host-side settings were (#250), kept by canonical path in the daemon database so a re-add
/// of the folder restores them. No in-memory cache: every call reads the rows, so entries survive a restart. Reads are
/// tolerant (one malformed entry is dropped alone); without a database, or when it can't be read, there are none and
/// nothing is written; write failures are logged, never thrown.
actor RememberedProjects {
    /// Its executor (#761): every change writes the database synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.remembered-projects"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "remembered-projects")
    fileprivate static let maxText = 1024
    private static let maxPath = 4096

    struct Entry: Codable, Equatable, Sendable {
        var name: String
        var trustedConfigHash: String?
        var defaultAccountID: AccountID?
        var defaultProvider: ProviderID?
        var removedAt: Date
        /// `Project.trustedLocalHash` (#517).
        var trustedLocalHash: String?
        /// `Project.trustedClaudeFiles` (#1271).
        var trustedClaudeFiles: [TrustItem]?
        /// `name` was the detected one (#902), not the person's. Nil: remembered before detection.
        var nameDetected: Bool?

        init(
            name: String, trustedConfigHash: String?, defaultAccountID: AccountID?, defaultProvider: ProviderID?, removedAt: Date,
            trustedLocalHash: String? = nil, trustedClaudeFiles: [TrustItem]? = nil, nameDetected: Bool? = nil
        ) {
            self.nameDetected = nameDetected
            self.name = name
            self.trustedClaudeFiles = trustedClaudeFiles
            self.trustedConfigHash = trustedConfigHash
            self.trustedLocalHash = trustedLocalHash
            self.defaultAccountID = defaultAccountID
            self.defaultProvider = defaultProvider
            self.removedAt = removedAt
        }

        private enum CodingKeys: String, CodingKey { case name, trustedConfigHash, defaultAccountID, defaultProvider, removedAt, trustedLocalHash, trustedClaudeFiles, nameDetected }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            trustedConfigHash = try container.decodeIfPresent(String.self, forKey: .trustedConfigHash)
            defaultAccountID = try container.decodeIfPresent(String.self, forKey: .defaultAccountID)
            defaultProvider = try container.decodeIfPresent(String.self, forKey: .defaultProvider).map { ProviderID($0) }
            removedAt = try container.decode(Date.self, forKey: .removedAt)
            trustedLocalHash = try container.decodeIfPresent(String.self, forKey: .trustedLocalHash)
            trustedClaudeFiles = try container.decodeIfPresent([TrustItem].self, forKey: .trustedClaudeFiles)
            nameDetected = (try? container.decodeIfPresent(Bool.self, forKey: .nameDetected)) ?? nil
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encodeIfPresent(trustedConfigHash, forKey: .trustedConfigHash)
            try container.encodeIfPresent(defaultAccountID, forKey: .defaultAccountID)
            try container.encodeIfPresent(defaultProvider?.rawValue, forKey: .defaultProvider)
            try container.encode(removedAt, forKey: .removedAt)
            try container.encodeIfPresent(trustedLocalHash, forKey: .trustedLocalHash)
            try container.encodeIfPresent(trustedClaudeFiles, forKey: .trustedClaudeFiles)
            try container.encodeIfPresent(nameDetected, forKey: .nameDetected)
        }

        /// Bounds that keep a hostile row from putting absurd values into a project.
        fileprivate var isSane: Bool {
            let limit = RememberedProjects.maxText
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= limit
                && (trustedConfigHash?.utf8.count ?? 0) <= limit
                && (trustedLocalHash?.utf8.count ?? 0) <= limit
                && (trustedClaudeFiles.map { items in
                    items.count <= TrustItem.claudeFiles.count && items.allSatisfy { $0.isClaudeFile && $0.value.utf8.count <= limit }
                } ?? true)
                && (defaultAccountID.map { !$0.isEmpty && $0.utf8.count <= limit } ?? true)
                && (defaultProvider.map { !$0.rawValue.isEmpty && $0.rawValue.utf8.count <= limit } ?? true)
        }
    }

    private let database: DaemonDatabase?

    init(database: DaemonDatabase?) { self.database = database }

    /// Remembers `entry` for the folder at `path`, replacing an older entry for the same place.
    func remember(path: String, entry: Entry, caseInsensitive: Bool) {
        guard let entries = load() else { return }
        let older = entries.keys.filter { URL.pathsMatch($0, path, caseInsensitive: caseInsensitive) }
        write { writer in
            for key in older { try writer.delete(.rememberedProject, id: key) }
            try writer.put(Self.row(path, entry), in: .rememberedProject)
        }
    }

    /// The entry for the folder at `path` (the latest when several spellings match), without removing it.
    func entry(for path: String, caseInsensitive: Bool) -> Entry? {
        load()?.filter { URL.pathsMatch($0.key, path, caseInsensitive: caseInsensitive) }.values.max { $0.removedAt < $1.removedAt }
    }

    /// Deletes the entry for the folder at `path` (every matching spelling).
    func forget(path: String, caseInsensitive: Bool) {
        guard let entries = load() else { return }
        let keys = entries.keys.filter { URL.pathsMatch($0, path, caseInsensitive: caseInsensitive) }
        guard !keys.isEmpty else { return }
        write { writer in
            for key in keys { try writer.delete(.rememberedProject, id: key) }
        }
    }

    /// Removes `id` as the remembered default account of every entry (the account is gone); the entries stay.
    func clearAccount(_ id: AccountID) {
        guard let entries = load() else { return }
        let changed = entries.filter { $0.value.defaultAccountID == id }
        guard !changed.isEmpty else { return }
        write { writer in
            for (path, var entry) in changed {
                entry.defaultAccountID = nil
                try writer.put(Self.row(path, entry), in: .rememberedProject)
            }
        }
    }

    /// The usable entries by path; nil when they can't be read.
    private func load() -> [String: Entry]? {
        guard let database else { return nil }
        let rows: [EntityRow]
        do {
            rows = try database.entities(.rememberedProject)
        } catch {
            Self.logger.error("Couldn't read remembered projects: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let decoder = PercolatorJSON.decoder()
        var entries: [String: Entry] = [:]
        for row in rows {
            guard row.id.hasPrefix("/"), row.id.utf8.count <= Self.maxPath,
                  let entry = try? decoder.decode(Entry.self, from: row.json), entry.isSane else { continue }
            entries[row.id] = entry
        }
        return entries
    }

    private static func row(_ path: String, _ entry: Entry) throws -> EntityRow {
        EntityRow(id: path, json: try PercolatorJSON.encoder().encode(entry))
    }

    private func write(_ body: (EntityWriter) throws -> Void) {
        do {
            try database?.writeEntities(body)
        } catch {
            Self.logger.error("Couldn't write remembered projects: \(error.localizedDescription, privacy: .public)")
        }
    }
}
