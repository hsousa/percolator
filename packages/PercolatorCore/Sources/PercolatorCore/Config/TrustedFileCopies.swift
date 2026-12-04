import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// The approved versions of a project's Claude project files (#744), so a review of a changed file can show what changed.
/// The list of the files an approval covered (by item value) and the approval it was recorded for (`binding` of
/// `Project.trustedClaudeFiles`, #1271) is a database row (`trustedFiles`, by project); each kept file is a `<sha256 hex>` copy in the daemon's project folder
/// (`<project dir>/trusted-files`, never the repo). Written on approval, deleted on revoke and on project removal; read
/// only while the project's approval is the recorded one, so a failed or older write never passes for the current one.
/// Only an aid to review: trust is the approved items.
/// Synchronous file work: callers on an actor run it in `BlockingIO`.
struct TrustedFileCopies: Sendable {
    let directory: URL
    private let project: ProjectID
    private let database: DaemonDatabase?

    init(project: ProjectID, projectDirectory: URL, database: DaemonDatabase?) {
        directory = projectDirectory.appending(path: "trusted-files", directoryHint: .isDirectory)
        self.project = project
        self.database = database
    }

    /// What a record of `items` (`Project.trustedClaudeFiles`) is bound to.
    static func binding(_ items: [TrustItem]) -> String { ConfigLoader.hash(of: items) }

    /// Largest stored manifest read; a real one lists two files.
    static let maxManifestBytes = 64 * 1024

    struct Manifest: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var file: String
            /// The approved item's value (`sha256:<hex> (N bytes)`, or why it isn't hashed).
            var value: String
            /// Whether a copy was kept (hashed and at most `TrustFileVersion.maxShownBytes`).
            var kept: Bool
        }

        /// The approval it was recorded for (`binding` of the approved items; before #1271 the shared gate hash).
        var trustHash: String?
        var files: [Entry]
    }

    /// Replaces the copies with `items`' (the approved Claude file items, pinned as `trustHash`) and `contents` (their
    /// bytes, by file; a file missing from it is listed without a copy). Copies no longer listed are deleted. The old
    /// record goes first: a write failing halfway leaves none rather than an older one.
    func record(items: [TrustItem], contents: [String: Data], trustHash: String?) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try removeManifest()
        var entries: [Manifest.Entry] = []
        var kept: Set<String> = []
        for item in items where item.isClaudeFile {
            var entry = Manifest.Entry(file: item.file, value: item.value, kept: false)
            if let data = contents[item.file], ClaudeProjectFiles.hashValue(of: data) == item.value {
                let name = ClaudeProjectFiles.hex(of: data)
                try write(data, to: directory.appending(path: name))
                kept.insert(name)
                entry.kept = true
            }
            entries.append(entry)
        }
        try save(Manifest(trustHash: trustHash, files: entries))
        for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] where Self.isCopyName(name) && !kept.contains(name) {
            try? manager.removeItem(at: directory.appending(path: name))
        }
    }

    /// Moves the record from `old` to `new` when a re-pin changed the hash but not the Claude files (an
    /// `agent.permissionMode` write, `SessionManager+Settings`). A record for another hash is left alone.
    func rebind(from old: String?, to new: String?) throws {
        guard var manifest = manifest(), manifest.trustHash == old else { return }
        manifest.trustHash = new
        try save(manifest)
    }

    /// Forgets every approved version (trust revoked).
    func clear() throws {
        // The record first; the copies go even when deleting it fails (the failure is thrown after).
        let record = Result { if database != nil { try removeManifest() } }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {}
        try record.get()
    }

    /// `file` as the approval pinned as `trustHash` had it: nil when that isn't known (no record, one for another hash, or
    /// unreadable), `.absent` when the approval had no such file.
    func approved(_ file: String, trustHash: String?) -> TrustFileVersion? {
        guard let manifest = manifest(), manifest.trustHash == trustHash else { return nil }
        guard let entry = manifest.files.first(where: { $0.file == file }) else { return .absent }
        guard ClaudeProjectFiles.isHashed(TrustItem(file: file, key: TrustItem.contentsKey, value: entry.value)) else {
            return TrustFileVersion(exists: true, unshownReason: ClaudeProjectFiles.unshownReason(for: entry.value))
        }
        let item = TrustItem(file: file, key: TrustItem.contentsKey, value: entry.value)
        guard entry.kept, let hex = item.contentHash?.hex, let data = read(directory.appending(path: hex)),
              ClaudeProjectFiles.hashValue(of: data) == entry.value
        else {
            return TrustFileVersion(exists: true, unshownReason: "Percolator has no copy of the version you approved.")
        }
        return ClaudeProjectFiles.shown(data)
    }

    private func removeManifest() throws {
        guard let database else { throw ProtocolError.databaseUnavailable }
        try database.writeEntities { try $0.delete(.trustedFiles, id: project.local) }
    }

    private func save(_ manifest: Manifest) throws {
        guard let database else { throw ProtocolError.databaseUnavailable }
        let row = EntityRow(id: project.local, json: try PercolatorJSON.encoder().encode(manifest))
        try database.writeEntities { try $0.put(row, in: .trustedFiles) }
    }

    private func manifest() -> Manifest? {
        guard let row = (try? database?.entities(.trustedFiles, owner: ""))?.first(where: { $0.id == project.local }),
              row.json.count <= Self.maxManifestBytes
        else { return nil }
        return try? PercolatorJSON.decoder().decode(Manifest.self, from: row.json)
    }

    /// A regular file's bytes (never through a link), nil past `limit` or on any failure.
    private func read(_ url: URL, limit: Int = TrustFileVersion.maxShownBytes) -> Data? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        // nil without an error: nothing left to read (an empty file).
        guard let data = try? handle.read(upToCount: limit + 1) ?? Data(), data.count <= limit else { return nil }
        return data
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func isCopyName(_ name: String) -> Bool {
        name.count == 64 && name.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}
