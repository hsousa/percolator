import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// The request side of the store: which agent's directory a request means, the finish pipeline and reads.
struct AttachmentService: SimulatorAttaching {
    let store: AttachmentStore
    let locate: @Sendable (AgentID) async -> (project: ProjectID, session: SessionID)?
    /// Bytes free for important use on the volume holding a path (nil = unreadable, the upload goes on). Tests inject one.
    var availableCapacity: @Sendable (URL) -> Int64? = AttachmentService.volumeAvailableCapacity
    /// Writes `ingest`'s bytes into the staged file. Tests inject a failing one.
    var writeStaged: @Sendable (Data, URL) async throws -> Void = AttachmentService.writeUpload

    /// Free space `attachment.begin` keeps beyond the upload's size.
    static let diskMargin: Int64 = 256 * 1024 * 1024

    /// `attachmentTooLarge` when the upload wouldn't leave `diskMargin` free on the volume of `location`'s store.
    func checkDiskSpace(for size: Int64, name: String, in location: AttachmentLocation) throws {
        guard let available = availableCapacity(location.directory), available < size + Self.diskMargin else { return }
        throw ProtocolError(code: .attachmentTooLarge, message: "Not enough free disk space on the host to store \(name)")
    }

    /// `volumeAvailableCapacityForImportantUsage` of the nearest existing directory at or above `url`.
    static func volumeAvailableCapacity(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            guard parent.path != probe.path else { return nil }
            probe = parent
        }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    /// The daemon's: agents resolve to their project and session through `sessions`.
    static func make(paths: PercolatorPaths, host: HostID, sessions: StateStore, database: DaemonDatabase?) -> AttachmentService {
        AttachmentService(store: AttachmentStore(paths: paths, host: host, agentIDs: { project in
            Set(await sessions.sessions(in: project).flatMap(\.ownedAgents).map(\.id.local))
        }, queued: { agent in
            database.flatMap { try? PromptQueueLog.attachments(queuedFor: agent, in: $0) }
        }), locate: { agent in
            guard let session = await sessions.session(owningAgent: agent) else { return nil }
            return (session.projectID, session.id)
        })
    }

    /// The session an agent belongs to (`notFound`), without touching the store: remote topic checks run on this first.
    func session(of agent: AgentID) async throws -> SessionID {
        guard let found = await locate(agent) else { throw ProtocolError(code: .notFound, message: "No such agent \(agent)") }
        return found.session
    }

    func location(for agent: AgentID) async throws -> (location: AttachmentLocation, session: SessionID) {
        guard let found = await locate(agent) else { throw ProtocolError(code: .notFound, message: "No such agent \(agent)") }
        return (try store.location(project: found.project, agent: agent), found.session)
    }

    /// `invalidRequest` unless `agent` can be a pending core agent's id (#907): of this host, a canonical lower-case UUID (the form the daemon mints its own agent ids in),
    /// so no two spellings share one directory on a case-insensitive volume.
    static func checkPendingShape(_ agent: AgentID, host: HostID) throws {
        guard agent.host == host, UUID(uuidString: agent.local)?.uuidString.lowercased() == agent.local else {
            throw ProtocolError(code: .invalidRequest, message: "A pending agent id must be a UUID of this host")
        }
    }

    /// The store location of a pending core agent of `project` (`attachment.begin` with a `projectID`): the id must be
    /// UUID-shaped. Nothing is created; `requireUnused` is the other half of the check (run after the directory is held).
    func pendingLocation(project: ProjectID, agent: AgentID) throws -> AttachmentLocation {
        try Self.checkPendingShape(agent, host: store.host)
        return try store.location(project: project, agent: agent)
    }

    /// `invalidRequest` when an agent has `agent`'s id.
    func requireUnused(_ agent: AgentID) async throws {
        if await locate(agent) != nil {
            throw ProtocolError(code: .invalidRequest, message: "\(agent) is an existing agent, not a pending one")
        }
    }

    /// Hashes and classifies the received file (off any actor), then commits it.
    func finish(_ upload: ConnectionUploads.Finished) async throws -> AttachmentInfo {
        defer { upload.holds?.release(upload.location.directory) }
        let examined: (AttachmentID, AttachmentKind)
        do {
            examined = try await Self.examine(upload.file)
        } catch {
            try? FileManager.default.removeItem(at: upload.file)
            throw error
        }
        return try await store.commit(upload: upload.file, in: upload.location, id: examined.0, name: upload.name, mimeType: upload.mimeType, kind: examined.1, size: upload.size)
    }

    /// Commits in-memory `data` (e.g. a simulator screenshot) as if uploaded for `agent`: staged in `.uploads/` (0600, written
    /// through the staged inode so the mode holds), then hashed and classified like `finish`, so the id equals an upload of
    /// the same bytes and a repeat dedups. The stored kind is classified from the bytes.
    func ingest(data: Data, name: String, mimeType: String, agent: AgentID) async throws -> AttachmentInfo {
        let (location, session) = try await location(for: agent)
        try checkDiskSpace(for: Int64(data.count), name: name, in: location)
        let file = try store.makeUploadFile(in: location)
        do { try await writeStaged(data, file) } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        let upload = ConnectionUploads.Finished(agent: agent, session: session, location: location, name: name, mimeType: mimeType,
                                            size: Int64(data.count), file: file, holds: nil)
        return try await finish(upload)
    }

    /// On the I/O queue, to completion: a cancelled caller never has the staged file removed under a running write.
    static func writeUpload(_ data: Data, to file: URL) async throws {
        try await BlockingIO.runToCompletion {
            Result {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.write(contentsOf: data)
            }
        }.get()
    }

    /// On the I/O queue, to completion: an upload already received commits even if its caller goes away.
    private static func examine(_ file: URL) async throws -> (AttachmentID, AttachmentKind) {
        try await BlockingIO.runToCompletion { Result { (try AttachmentFile.digest(of: file), AttachmentFile.kind(of: file)) } }.get()
    }

    /// `attachment.derive` (#271): the stored image resized (`ImageResizer`, off any actor) and committed like an ingest
    /// (unsent: swept like any unsent upload). Not an image, or a preset that leaves it as it is → the source's own info.
    func derive(_ params: AttachmentDeriveParams) async throws -> AttachmentInfo {
        let (location, _) = try await location(for: params.agentID)
        guard let info = await store.info(params.id, in: location), let url = await store.fileURL(params.id, in: location) else {
            throw AttachmentStore.notFound(params.id)
        }
        guard info.kind == .image else { return info }
        // Decoding reads the stored file: on the I/O queue (#762).
        let preset = params.imageSize
        let (resized, readable) = try await BlockingIO.run {
            let resized = ImageResizer.resize(.file(url), to: preset)
            return (resized, resized != nil || ImageResizer.probe(.file(url)) != nil)
        }
        guard let resized else {
            // nil is also an unreadable file (swept, replaced): never answer a source that is gone as the result.
            guard readable else { throw AttachmentStore.notFound(params.id) }
            return info
        }
        return try await ingest(data: resized.data, name: ImageResizer.fileName(info.name, for: resized.mimeType),
                                mimeType: resized.mimeType, agent: params.agentID)
    }

    func read(_ params: AttachmentReadParams) async throws -> AttachmentData {
        let (location, _) = try await location(for: params.agentID)
        guard let info = await store.info(params.id, in: location), let url = await store.fileURL(params.id, in: location) else {
            throw AttachmentStore.notFound(params.id)
        }
        guard info.size <= AttachmentLimits.maxReadBytes else {
            throw ProtocolError(code: .attachmentTooLarge, message: "\(info.name) is too large to read back")
        }
        let data: Data
        do {
            data = try await BlockingIO.run { try Data(contentsOf: url, options: .mappedIfSafe) }
        } catch {
            throw AttachmentStore.notFound(params.id)
        }
        return AttachmentData(info: info, data: data)
    }
}
