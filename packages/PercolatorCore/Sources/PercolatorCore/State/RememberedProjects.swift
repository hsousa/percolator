import Foundation
import os
import PercolatorProtocol

/// What a removed project's host-side settings were (#250), kept by canonical path in `<home>/remembered-projects.json`
/// so a re-add of the folder restores them. No in-memory cache: every call reads the file, so entries survive a restart.
/// Reads are tolerant (an unreadable or wrongly shaped file is empty, one malformed entry is dropped alone); a file of a
/// newer `version` is ignored and never overwritten; write failures are logged, never thrown.
actor RememberedProjects {
    /// Its executor (#761): every change rewrites the file synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.remembered-projects"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "remembered-projects")
    static let version = 1
    fileprivate static let maxText = 1024
    private static let maxPath = 4096
    static let maxFileBytes = 4 * 1024 * 1024

    struct Entry: Codable, Equatable, Sendable {
        var name: String
        var trustedConfigHash: String?
        var defaultAccountID: AccountID?
        var defaultProvider: ProviderID?
        var removedAt: Date
        /// `Project.trustedLocalHash` (#517).
        var trustedLocalHash: String?

        init(
            name: String, trustedConfigHash: String?, defaultAccountID: AccountID?, defaultProvider: ProviderID?, removedAt: Date,
            trustedLocalHash: String? = nil
        ) {
            self.name = name
            self.trustedConfigHash = trustedConfigHash
            self.trustedLocalHash = trustedLocalHash
            self.defaultAccountID = defaultAccountID
            self.defaultProvider = defaultProvider
            self.removedAt = removedAt
        }

        private enum CodingKeys: String, CodingKey { case name, trustedConfigHash, defaultAccountID, defaultProvider, removedAt, trustedLocalHash }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            trustedConfigHash = try container.decodeIfPresent(String.self, forKey: .trustedConfigHash)
            defaultAccountID = try container.decodeIfPresent(String.self, forKey: .defaultAccountID)
            defaultProvider = try container.decodeIfPresent(String.self, forKey: .defaultProvider).map { ProviderID($0) }
            removedAt = try container.decode(Date.self, forKey: .removedAt)
            trustedLocalHash = try container.decodeIfPresent(String.self, forKey: .trustedLocalHash)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encodeIfPresent(trustedConfigHash, forKey: .trustedConfigHash)
            try container.encodeIfPresent(defaultAccountID, forKey: .defaultAccountID)
            try container.encodeIfPresent(defaultProvider?.rawValue, forKey: .defaultProvider)
            try container.encode(removedAt, forKey: .removedAt)
            try container.encodeIfPresent(trustedLocalHash, forKey: .trustedLocalHash)
        }

        /// Bounds that keep a hostile file from putting absurd values into a project.
        fileprivate var isSane: Bool {
            let limit = RememberedProjects.maxText
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= limit
                && (trustedConfigHash?.utf8.count ?? 0) <= limit
                && (trustedLocalHash?.utf8.count ?? 0) <= limit
                && (defaultAccountID.map { !$0.isEmpty && $0.utf8.count <= limit } ?? true)
                && (defaultProvider.map { !$0.rawValue.isEmpty && $0.rawValue.utf8.count <= limit } ?? true)
        }
    }

    private struct File: Encodable {
        var version: Int
        var projects: [String: Entry]
    }

    private enum Loaded {
        case entries([String: Entry])
        /// A file this daemon can't vouch for (newer `version`, unreadable, oversized): read as empty, never overwritten.
        case leaveAlone
    }

    private let url: URL

    init(url: URL) { self.url = url }

    /// Remembers `entry` for the folder at `path`, replacing an older entry for the same place.
    func remember(path: String, entry: Entry, caseInsensitive: Bool) {
        guard case var .entries(entries) = load() else { return }
        for key in entries.keys where URL.pathsMatch(key, path, caseInsensitive: caseInsensitive) { entries[key] = nil }
        entries[path] = entry
        save(entries)
    }

    /// The entry for the folder at `path` (the latest when several spellings match), without removing it.
    func entry(for path: String, caseInsensitive: Bool) -> Entry? {
        guard case let .entries(entries) = load() else { return nil }
        return entries.filter { URL.pathsMatch($0.key, path, caseInsensitive: caseInsensitive) }.values.max { $0.removedAt < $1.removedAt }
    }

    /// Deletes the entry for the folder at `path` (every matching spelling).
    func forget(path: String, caseInsensitive: Bool) {
        guard case var .entries(entries) = load() else { return }
        let keys = entries.keys.filter { URL.pathsMatch($0, path, caseInsensitive: caseInsensitive) }
        guard !keys.isEmpty else { return }
        for key in keys { entries[key] = nil }
        save(entries)
    }

    /// Removes `id` as the remembered default account of every entry (the account is gone); the entries stay.
    func clearAccount(_ id: AccountID) {
        guard case var .entries(entries) = load() else { return }
        var changed = false
        for (key, var entry) in entries where entry.defaultAccountID == id {
            entry.defaultAccountID = nil
            entries[key] = entry
            changed = true
        }
        if changed { save(entries) }
    }

    private func load() -> Loaded {
        // Only a missing file is empty: any other read problem (permissions, a directory in the way, a huge file) leaves
        // the file alone rather than risk replacing entries that may be fine.
        guard FileManager.default.fileExists(atPath: url.path) else { return .entries([:]) }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        if let size, size > Self.maxFileBytes {
            Self.logger.error("remembered-projects.json is \(size, privacy: .public) bytes; leaving it alone")
            return .leaveAlone
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .entries([:])
        } catch {
            Self.logger.error("Couldn't read remembered projects, leaving the file alone: \(error.localizedDescription, privacy: .public)")
            return .leaveAlone
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = root["version"] as? Int else { return .entries([:]) }
        if version > Self.version {
            Self.logger.error("remembered-projects.json is from a newer Percolator; leaving it alone")
            return .leaveAlone
        }
        guard version == Self.version, let projects = root["projects"] as? [String: Any] else { return .entries([:]) }
        let decoder = PercolatorJSON.decoder()
        var entries: [String: Entry] = [:]
        for (key, value) in projects {
            guard key.hasPrefix("/"), key.utf8.count <= Self.maxPath, JSONSerialization.isValidJSONObject(value),
                  let raw = try? JSONSerialization.data(withJSONObject: value),
                  let entry = try? decoder.decode(Entry.self, from: raw), entry.isSane else { continue }
            entries[key] = entry
        }
        return .entries(entries)
    }

    private func save(_ entries: [String: Entry]) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PercolatorJSON.encoder().encode(File(version: Self.version, projects: entries)).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Couldn't write remembered projects: \(error.localizedDescription, privacy: .public)")
        }
    }
}
