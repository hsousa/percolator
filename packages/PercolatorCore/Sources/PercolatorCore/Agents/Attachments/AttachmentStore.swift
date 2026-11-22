import Foundation
import os
import PercolatorProtocol
import Synchronization

/// One agent's store directory, and the project's queue directory (the sweep spares what that agent's queue references).
struct AttachmentLocation: Hashable, Sendable {
    let agent: AgentID
    let directory: URL
    let queueDirectory: URL
    var uploads: URL { directory.appending(path: ".uploads", directoryHint: .isDirectory) }
}

/// Every agent's uploaded attachments (`Agents/Attachments/AGENTS.md`). One actor for the daemon, so commits, `markSent`
/// and sweeps of one agent's `index.json` never interleave; hashing and classification happen before `commit`, off it.
actor AttachmentStore {
    /// Its executor (#761): commits, index read-modify-writes and sweeps touch files synchronously (an index write never interleaves with another), so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.attachments"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let unsentLifetime: TimeInterval = 7 * 24 * 3600
    static let sweepInterval: Duration = .seconds(24 * 3600)
    /// How long a pending directory (no agent has its id) may sit untouched before the sweep removes it (#907).
    static let pendingLifetime: TimeInterval = 24 * 3600
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "attachments")

    let paths: PercolatorPaths
    let host: HostID
    private let now: @Sendable () -> Date
    /// The local ids of a project's agents (the pending sweep); nil = unknown, the pending sweep skips the project.
    private let agentIDs: @Sendable (ProjectID) async -> Set<String>?
    /// Agent directories with an upload open (`attachment.begin` to its commit): `movePending`/`discardPending`/the sweep leave them.
    nonisolated let holds = UploadHolds()

    private struct Cached {
        var signature: AttachmentIndex.Signature?
        var entries: [AttachmentID: AttachmentIndexEntry]
    }

    /// Decoded `index.json` per agent directory; dropped on every write and whenever the file's size/mtime differ.
    private var cache: [URL: Cached] = [:]

    init(
        paths: PercolatorPaths, host: HostID, now: @escaping @Sendable () -> Date = Date.init,
        agentIDs: @escaping @Sendable (ProjectID) async -> Set<String>? = { _ in nil }
    ) {
        self.paths = paths
        self.host = host
        self.now = now
        self.agentIDs = agentIDs
    }

    /// `attachment.movePending` (#907): `from`'s directory renamed to `to`'s (a draft switched project). Nothing to move = done.
    /// Refused (`invalidRequest`) while an upload into either is open or the target exists; `notFound` when the target's
    /// project is gone (the source stays).
    func movePending(from source: AttachmentLocation, to destination: AttachmentLocation) async throws {
        let manager = FileManager.default
        try holds.whileUnheld([source.directory, destination.directory], else: Self.uploadOpen) {
            guard manager.fileExists(atPath: source.directory.path) else { return }
            if manager.fileExists(atPath: destination.directory.path) {
                // A cancelled begin leaves only `.uploads/` behind: that shell never blocks the move.
                let shell = ((try? manager.contentsOfDirectory(atPath: destination.directory.path)) ?? []).allSatisfy { $0 == ".uploads" }
                guard shell else {
                    throw ProtocolError(code: .invalidRequest, message: "That project already has attachments for this draft")
                }
                try manager.removeItem(at: destination.directory)
            }
            // One level at a time below the project's existing directory: a removed project is never recreated.
            try Self.makeAttachmentsDirectory(of: destination)
            try manager.moveItem(at: source.directory, to: destination.directory)
        }
        cache[source.directory] = nil
        cache[destination.directory] = nil
    }

    /// `attachment.discardPending` (#907): the directory removed; none = done. Refused while an upload into it is open.
    func discardPending(_ location: AttachmentLocation) async throws {
        defer { cache[location.directory] = nil }
        try holds.whileUnheld([location.directory], else: Self.uploadOpen) {
            guard FileManager.default.fileExists(atPath: location.directory.path) else { return }
            try FileManager.default.removeItem(at: location.directory)
        }
    }

    private static let uploadOpen = ProtocolError(code: .invalidRequest, message: "An upload into these attachments is still open")

    static func notFound(_ id: AttachmentID) -> ProtocolError {
        ProtocolError(code: .attachmentNotFound, message: "No attachment \(id.rawValue)")
    }

    nonisolated func location(project: ProjectID, agent: AgentID) throws -> AttachmentLocation {
        guard PercolatorPaths.isSafeFileName(agent.local) else {
            throw ProtocolError(code: .invalidRequest, message: "No attachments for agent \(agent)")
        }
        let projectDirectory = paths.projectDirectory(project)
        return AttachmentLocation(
            agent: agent,
            directory: projectDirectory.appending(path: "attachments", directoryHint: .isDirectory).appending(path: agent.local, directoryHint: .isDirectory),
            queueDirectory: projectDirectory.appending(path: "queue", directoryHint: .isDirectory)
        )
    }

    /// A new empty 0600 file under `.uploads/` for one upload's bytes. `notFound` once the project's directory is gone (a
    /// removal never comes back as a stray `attachments/` dir).
    nonisolated func makeUploadFile(in location: AttachmentLocation) throws -> URL {
        try Self.makeAgentDirectory(location)
        try Self.makePrivateChild(location.uploads)
        let url = location.uploads.appending(path: UUID().uuidString.lowercased(), directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ProtocolError(code: .internalError, message: "Can't stage the upload")
        }
        return url
    }

    /// Moves a finished upload into `<sha>/<name>` and records it; the same id again keeps the first copy and name and only
    /// refreshes `uploadedAt`. The upload file is gone afterwards either way, and a failure leaves no half entry.
    func commit(upload: URL, in location: AttachmentLocation, id: AttachmentID, name: String, mimeType: String, kind: AttachmentKind, size: Int64) async throws -> AttachmentInfo {
        defer { try? FileManager.default.removeItem(at: upload) }
        var entries = await liveEntries(in: location)
        if var existing = entries[id] {
            existing.uploadedAt = now()
            entries[id] = existing
            try write(entries, in: location)
            return existing.info
        }
        let entry = AttachmentIndexEntry(
            id: id, name: AttachmentFile.sanitisedName(name), kind: kind, mimeType: AttachmentFile.sanitisedMimeType(mimeType),
            size: size, uploadedAt: now(), sentAt: nil
        )
        let destination = AttachmentIndex.file(id, name: entry.name, in: location.directory)
        let shaDirectory = destination.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: shaDirectory) // an orphan from a lost index write
        try Self.makeAgentDirectory(location)
        try Self.makePrivateChild(shaDirectory)
        do {
            try FileManager.default.moveItem(at: upload, to: destination)
            entries[id] = entry
            try write(entries, in: location)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: shaDirectory)
            throw error
        }
        return entry.info
    }

    func info(_ id: AttachmentID, in location: AttachmentLocation) async -> AttachmentInfo? {
        await liveEntry(id, in: location)?.info
    }

    func fileURL(_ id: AttachmentID, in location: AttachmentLocation) async -> URL? {
        await liveEntry(id, in: location).map { AttachmentIndex.file($0.id, name: $0.name, in: location.directory) }
    }

    func index(in location: AttachmentLocation) async -> [AttachmentID: AttachmentInfo] {
        await liveEntries(in: location).mapValues(\.info)
    }

    /// Sent-bytes hash → stored id for every live entry (`AttachmentIndexEntry.sentHashes`), for rebuilt transcripts.
    func aliases(in location: AttachmentLocation) async -> [AttachmentID: AttachmentID] {
        var result: [AttachmentID: AttachmentID] = [:]
        for entry in await liveEntries(in: location).values {
            for hash in entry.sentHashes ?? [] where result[hash] == nil { result[hash] = entry.id }
        }
        return result
    }

    /// Remembers that `sent` (the hash of the bytes a provider sent) stands for the stored attachment: a transcript holds the
    /// sent bytes, not the upload. Throws when the index can't be written; callers log it (a rebuild then omits the image).
    func recordSentHashes(_ sent: [AttachmentID: AttachmentID], in location: AttachmentLocation) async throws {
        var entries = await liveEntries(in: location)
        var changed = false
        for (hash, id) in sent where hash != id {
            guard var entry = entries[id], !(entry.sentHashes ?? []).contains(hash) else { continue }
            var hashes = entry.sentHashes ?? []
            hashes.append(hash)
            entry.sentHashes = Array(hashes.suffix(AttachmentIndexEntry.maxSentHashes))
            entries[id] = entry
            changed = true
        }
        if changed { try write(entries, in: location) }
    }

    /// Every attachment with its file, in the given order; the first unknown id fails the lot.
    func resolve(_ attachments: [PromptAttachment], in location: AttachmentLocation) async throws -> [ResolvedAttachment] {
        let entries = await liveEntries(in: location)
        return try attachments.map { attachment in
            guard let entry = entries[attachment.id] else { throw Self.notFound(attachment.id) }
            return ResolvedAttachment(number: attachment.number, info: entry.info, path: AttachmentIndex.file(entry.id, name: entry.name, in: location.directory))
        }
    }

    /// Records delivery: a sent attachment is never swept. Already-sent entries keep their first `sentAt`. Throws when the
    /// index can't be written (the delivery is then not recorded and a later sweep could take an unsent-looking file).
    func markSent(_ ids: [AttachmentID], in location: AttachmentLocation) async throws {
        var entries = await liveEntries(in: location)
        var changed = false
        for id in ids where entries[id] != nil && entries[id]?.sentAt == nil {
            entries[id]?.sentAt = now()
            changed = true
        }
        if changed { try write(entries, in: location) }
    }

    /// Deletes unsent entries older than `unsentLifetime` that the agent's persisted queue doesn't reference, and `<sha>`
    /// directories no entry names once they are older than `unsentLifetime` too, in every project's `attachments/`.
    func sweep() async {
        let cutoff = now().addingTimeInterval(-Self.unsentLifetime)
        let manager = FileManager.default
        for location in allLocations() {
            var entries = await liveEntries(in: location)
            let queued = Set(PromptQueueLog(directory: location.queueDirectory).read(location.agent).items.flatMap { $0.attachments ?? [] }.map(\.id))
            let expired = entries.values.filter { $0.sentAt == nil && $0.uploadedAt < cutoff && !queued.contains($0.id) }.map(\.id)
            if !expired.isEmpty {
                var kept = entries
                for id in expired { kept[id] = nil }
                do {
                    try write(kept, in: location)
                    entries = kept
                    for id in expired { try? manager.removeItem(at: location.directory.appending(path: id.rawValue, directoryHint: .isDirectory)) }
                } catch {
                    Self.logger.error("Can't write \(location.directory.path, privacy: .public)/index.json in the sweep: \(error.localizedDescription, privacy: .public)")
                }
            }
            for child in (try? manager.contentsOfDirectory(atPath: location.directory.path)) ?? [] {
                guard let id = AttachmentID(rawValue: child), entries[id] == nil else { continue }
                let directory = location.directory.appending(path: child, directoryHint: .isDirectory)
                guard let modified = (try? manager.attributesOfItem(atPath: directory.path))?[.modificationDate] as? Date, modified < cutoff else { continue }
                try? manager.removeItem(at: directory)
            }
        }
        await sweepPending()
    }

    /// Pending directories (#907) no agent of their project has: no sent entry, no open upload, untouched for
    /// `pendingLifetime`. A project whose agents are unknown (`agentIDs` nil) is left alone.
    private func sweepPending() async {
        let manager = FileManager.default
        let cutoff = now().addingTimeInterval(-Self.pendingLifetime)
        let projects = (try? manager.contentsOfDirectory(atPath: paths.projectsRoot.path)) ?? []
        for name in projects.filter(PercolatorPaths.isSafeFileName) {
            let project = ProjectID(host: host, local: name)
            let attachments = paths.projectDirectory(project).appending(path: "attachments", directoryHint: .isDirectory)
            let children = ((try? manager.contentsOfDirectory(atPath: attachments.path)) ?? []).filter(PercolatorPaths.isSafeFileName)
            guard !children.isEmpty, let agents = await agentIDs(project) else { continue }
            for child in children where !agents.contains(child) && Self.isPendingName(child) {
                guard let location = try? location(project: project, agent: AgentID(host: host, local: child)),
                      let modified = Self.lastTouched(location.directory), modified < cutoff else { continue }
                let entries = await liveEntries(in: location)
                guard !entries.values.contains(where: { $0.sentAt != nil }) else { continue }
                // Re-checked under the holds lock: an upload that began meanwhile keeps its directory.
                try? holds.whileUnheld([location.directory], else: Self.uploadOpen) {
                    try? manager.removeItem(at: location.directory)
                }
                cache[location.directory] = nil
            }
        }
    }

    /// A pending id's directory name: a lower-case UUID (`AttachmentService.checkPendingShape`).
    private static func isPendingName(_ name: String) -> Bool { UUID(uuidString: name)?.uuidString.lowercased() == name }

    /// When a pending directory last changed: its newest child other than `.uploads` (the startup `clearUploads` removes that
    /// and so bumps the directory's own time on every restart), else its own time.
    private static func lastTouched(_ directory: URL) -> Date? {
        let manager = FileManager.default
        func modified(_ name: String?) -> Date? {
            let url = name.map { directory.appending(path: $0) } ?? directory
            return (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        let children = ((try? manager.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0 != ".uploads" }
        return children.compactMap(modified).max() ?? modified(nil)
    }

    /// Partial uploads die with their connection; at startup none can be live.
    func clearUploads() {
        let manager = FileManager.default
        for location in allLocations() {
            try? manager.removeItem(at: location.uploads)
            // A conversion killed mid-write leaves `PrivateFile`'s `.<name>.<uuid>.tmp` (`..converted…`) in its `<sha>` dir.
            for child in (try? manager.contentsOfDirectory(atPath: location.directory.path)) ?? [] where AttachmentID(rawValue: child) != nil {
                let directory = location.directory.appending(path: child, directoryHint: .isDirectory)
                for file in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] where file.hasPrefix("..converted") && file.hasSuffix(".tmp") {
                    try? manager.removeItem(at: directory.appending(path: file, directoryHint: .notDirectory))
                }
            }
        }
    }

    // MARK: - Index access

    /// Recoveries in progress, by agent directory: every access to that directory waits for its recovery and then reads again.
    private var recovering: [URL: Task<Void, Never>] = [:]

    /// The decoded index (cached). An unreadable `index.json` is moved to `index.json.corrupt` and rebuilt from the files
    /// on disk, all marked sent, so nothing is ever treated as an orphan or expired because the index was lost. The rebuild's
    /// classification runs off the actor (`AttachmentIndex.rebuild`, `@concurrent`) while every other access to that
    /// directory waits. Callers get the entries with no suspension left before their own synchronous write, so a
    /// read-modify-write of one index never interleaves with another.
    private func loaded(_ location: AttachmentLocation) async -> [AttachmentID: AttachmentIndexEntry] {
        let directory = location.directory
        while true {
            if let pending = recovering[directory] {
                await pending.value
                continue
            }
            let signature = AttachmentIndex.signature(of: directory)
            if let cached = cache[directory], cached.signature == signature { return cached.entries }
            let moveAside: Bool
            switch AttachmentIndex.load(directory) {
            case .entries(let loaded):
                cache[directory] = Cached(signature: signature, entries: loaded)
                return loaded
            case .unreadable: moveAside = true
            case .missing: moveAside = false
            }
            // The task clears its own entry (on the actor, as it ends), so a waiter resuming never finds a finished one.
            let task = Task {
                await self.recover(location, moveAside: moveAside)
                self.recovering[directory] = nil
            }
            recovering[directory] = task
            await task.value
        }
    }

    /// Rebuilds from disk into the cache. `moveAside` (an unreadable index) keeps the bad file as `index.json.corrupt`; a
    /// missing index with nothing on disk stays empty and writes nothing.
    private func recover(_ location: AttachmentLocation, moveAside: Bool) async {
        let manager = FileManager.default
        let directory = location.directory
        if moveAside {
            let aside = directory.appending(path: AttachmentIndex.corruptFileName)
            try? manager.removeItem(at: aside)
            do {
                try manager.moveItem(at: directory.appending(path: AttachmentIndex.fileName), to: aside)
            } catch {
                Self.logger.error("Can't move aside the unreadable \(directory.path, privacy: .public)/index.json: \(error.localizedDescription, privacy: .public)")
            }
        }
        let entries = await AttachmentIndex.rebuild(directory, recoveredAt: now())
        defer { cache[directory] = Cached(signature: AttachmentIndex.signature(of: directory), entries: entries) }
        if !moveAside, entries.isEmpty { return }
        Self.logger.error("Attachment index of \(directory.path, privacy: .public) \(moveAside ? "unreadable" : "missing"): rebuilt \(entries.count) entries from disk")
        do {
            try AttachmentIndex.write(entries, to: directory)
        } catch {
            Self.logger.error("Can't write the rebuilt \(directory.path, privacy: .public)/index.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func exists(_ entry: AttachmentIndexEntry, in location: AttachmentLocation) -> Bool {
        FileManager.default.fileExists(atPath: AttachmentIndex.file(entry.id, name: entry.name, in: location.directory).path)
    }

    private func liveEntry(_ id: AttachmentID, in location: AttachmentLocation) async -> AttachmentIndexEntry? {
        guard let entry = await loaded(location)[id], exists(entry, in: location) else { return nil }
        return entry
    }

    /// Entries whose stored file is still there (a deleted file drops its entry at the next write).
    private func liveEntries(in location: AttachmentLocation) async -> [AttachmentID: AttachmentIndexEntry] {
        await loaded(location).filter { exists($0.value, in: location) }
    }

    private func write(_ entries: [AttachmentID: AttachmentIndexEntry], in location: AttachmentLocation) throws {
        cache[location.directory] = nil
        try AttachmentIndex.write(entries, to: location.directory)
    }

    private func allLocations() -> [AttachmentLocation] {
        let manager = FileManager.default
        let projects = (try? manager.contentsOfDirectory(atPath: paths.projectsRoot.path)) ?? []
        return projects.filter(PercolatorPaths.isSafeFileName).flatMap { project -> [AttachmentLocation] in
            let attachments = paths.projectsRoot.appending(path: project, directoryHint: .isDirectory).appending(path: "attachments", directoryHint: .isDirectory)
            let agents = (try? manager.contentsOfDirectory(atPath: attachments.path)) ?? []
            return agents.filter(PercolatorPaths.isSafeFileName).compactMap { agent in
                try? location(project: ProjectID(host: host, local: project), agent: AgentID(host: host, local: agent))
            }
        }
    }

    /// Copies `source`'s store into `destination`'s, a fork's new agent (#147): `index.json` and every `<sha>/` dir (a
    /// `.converted-v1.png` sibling included), cloned on APFS by `FileManager`; `.uploads/` and `index.json.corrupt` are
    /// skipped. Off the actor, on `BlockingIO`: it reads `source` as files (an index write is an atomic rename) and writes
    /// only `destination`, a new agent's dir nothing reads yet. False when the source has nothing to copy. A failure throws,
    /// leaving a partial copy for the caller to remove (`removeStore`).
    static func copyStore(from source: AttachmentLocation, to destination: AttachmentLocation) async throws -> Bool {
        try await BlockingIO.run {
            let manager = FileManager.default
            let items = ((try? manager.contentsOfDirectory(atPath: source.directory.path)) ?? [])
                .filter { $0 != ".uploads" && $0 != AttachmentIndex.corruptFileName }
            guard !items.isEmpty else { return false }
            try makeAgentDirectory(destination)
            for item in items {
                try manager.copyItem(at: source.directory.appending(path: item), to: destination.directory.appending(path: item))
            }
            return true
        }
    }

    /// Rewrites `source`'s store paths in a fork's transcript (`[File #n: …]`, an unsendable `[Image #n: …]`) to
    /// `destination`'s (#147), plain and with JSON-escaped slashes, so its rebuild resolves them against its own copy and
    /// the agent reads that copy. Atomic, permissions kept; untouched when no path matches. On `BlockingIO`.
    static func repointPaths(in file: URL, from source: AttachmentLocation, to destination: AttachmentLocation) async throws {
        try await BlockingIO.run {
            let manager = FileManager.default
            var data = try Data(contentsOf: file)
            let original = data
            for escaped in [false, true] {
                func prefix(_ location: AttachmentLocation) -> Data {
                    let path = location.directory.path + "/"
                    return Data((escaped ? path.replacingOccurrences(of: "/", with: "\\/") : path).utf8)
                }
                data.replace(prefix(source), with: prefix(destination))
            }
            guard data != original else { return }
            let permissions = try manager.attributesOfItem(atPath: file.path)[.posixPermissions]
            try data.write(to: file, options: .atomic)
            if let permissions { try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path) }
        }
    }

    /// Removes an agent's whole store directory (a fork's copy when the fork fails, #147); nothing when there is none.
    func removeStore(_ location: AttachmentLocation) {
        cache[location.directory] = nil
        try? FileManager.default.removeItem(at: location.directory)
    }

    static let projectGone = ProtocolError(code: .notFound, message: "The project is gone")

    /// `attachments/<agent>/`, made one level at a time below the project's existing directory, so a project removed
    /// meanwhile is never recreated: its absence is `notFound`.
    private static func makeAgentDirectory(_ location: AttachmentLocation) throws {
        try makeAttachmentsDirectory(of: location)
        try makePrivateChild(location.directory)
    }

    /// The project's `attachments/` (0700), only below its existing directory.
    private static func makeAttachmentsDirectory(of location: AttachmentLocation) throws {
        let attachments = location.directory.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: attachments.deletingLastPathComponent().path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw projectGone
        }
        try makePrivateChild(attachments)
    }

    /// A 0700 directory whose parent must already exist (no intermediates); one already there is kept. A missing parent
    /// (removed meanwhile) is `notFound`.
    private static func makePrivateChild(_ url: URL) throws {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { return }
            if !manager.fileExists(atPath: url.deletingLastPathComponent().path) { throw projectGone }
            throw error
        }
    }
}

/// Directories with an upload in flight, counted: held from `attachment.begin` until the upload is cancelled, dropped with its
/// connection, refused, or its commit is done.
final class UploadHolds: Sendable {
    private let counts = Mutex<[URL: Int]>([:])

    func hold(_ directory: URL) { counts.withLock { $0[directory, default: 0] += 1 } }

    func release(_ directory: URL) {
        counts.withLock { counts in
            guard let count = counts[directory] else { return }
            counts[directory] = count > 1 ? count - 1 : nil
        }
    }

    func isHeld(_ directory: URL) -> Bool { counts.withLock { $0[directory] != nil } }

    /// Runs `body` while none of `directories` is held and no `hold` can start meanwhile; `refusal` when one is held.
    func whileUnheld<T>(_ directories: [URL], else refusal: ProtocolError, _ body: () throws -> T) throws -> T {
        try counts.withLock { counts in
            guard !directories.contains(where: { counts[$0] != nil }) else { throw refusal }
            return try body()
        }
    }
}
