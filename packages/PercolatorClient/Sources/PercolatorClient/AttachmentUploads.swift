import Foundation
import Observation
import PercolatorProtocol
import UniformTypeIdentifiers

public struct UploadToken: Hashable, Sendable, Codable {
    public let rawValue: UUID
    public init() { rawValue = UUID() }
}

public enum UploadSource: Sendable, Equatable {
    case file(URL)
    case data(Data, name: String, mimeType: String)
}

public enum UploadFailure: Hashable, Sendable, Codable {
    case tooLarge, connectionLost, unreadable, missing
    case refused(String)
}

public enum UploadState: Hashable, Sendable {
    case uploading(Double)
    case ready(AttachmentInfo)
    case failed(UploadFailure)
}

/// One agent's attachment uploads (`attachment.begin` → chunks → `finish`), owned per host by `AttachmentUploadsRegistry`
/// so they outlive the composer. The only client code that reads files: the ones the person picked, pasted or dropped.
@MainActor @Observable
public final class AttachmentUploads {
    typealias Described = (name: String, mimeType: String, kind: AttachmentKind, size: Int64?)

    public private(set) var states: [UploadToken: UploadState] = [:]
    /// Called when an upload becomes `.ready`; the registry wires it to `AttachmentPreviews.noteStored`.
    @ObservationIgnored var onReady: (@MainActor (AttachmentInfo) -> Void)?
    let agentID: AgentID
    @ObservationIgnored private let transport: @MainActor () -> (any AttachmentTransport)?
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var sources: [UploadToken: UploadSource] = [:]
    @ObservationIgnored private var tasks: [UploadToken: Task<Void, Never>] = [:]
    /// The daemon's id of each upload between `begin` and its end, for `cancel`.
    @ObservationIgnored private var uploadIDs: [UploadToken: UInt32] = [:]
    /// `attachment.cancel` requests still unanswered: the topic is held until they are (a remote daemon refuses them without it).
    @ObservationIgnored private var pendingCancels = 0

    public init(agent: AgentID, transport: @escaping @MainActor () -> (any AttachmentTransport)?, topic: SessionTopic? = nil) {
        agentID = agent
        self.transport = transport
        hold = TopicHold(topic)
    }

    public func start(_ source: UploadSource) -> UploadToken {
        let token = UploadToken()
        sources[token] = source
        run(token)
        return token
    }

    /// Uploads a failed one again from the source (a file is read anew: `.unreadable` if it is gone).
    public func retry(_ token: UploadToken) {
        guard case .failed? = states[token], sources[token] != nil, tasks[token] == nil else { return }
        run(token)
    }

    /// Stops the upload, tells the daemon (`attachment.cancel`) and forgets the token. The cancel goes out from a task of
    /// its own (a cancelled task's request is refused); when `begin` is still in flight it goes out as soon as it returns.
    public func cancel(_ token: UploadToken) {
        tasks.removeValue(forKey: token)?.cancel()
        if let id = uploadIDs.removeValue(forKey: token) { sendCancel(id) }
        forget(token)
    }

    public func forget(_ token: UploadToken) {
        states[token] = nil
        sources[token] = nil
    }

    public func source(of token: UploadToken) -> UploadSource? { sources[token] }

    public nonisolated static func describe(_ source: UploadSource) -> (name: String, mimeType: String, kind: AttachmentKind, size: Int64?) {
        switch source {
        case .file(let url):
            let type = UTType(filenameExtension: url.pathExtension)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            return (url.lastPathComponent, type?.preferredMIMEType ?? "application/octet-stream", type?.conforms(to: .image) == true ? .image : .file, size)
        case .data(let data, let name, let mimeType):
            let isImage = UTType(mimeType: mimeType)?.conforms(to: .image) == true
            return (name, mimeType, isImage ? .image : .file, Int64(data.count))
        }
    }

    private func run(_ token: UploadToken) {
        guard let source = sources[token] else { return }
        states[token] = .uploading(0)
        tasks[token] = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.upload(source, token: token)
            self.tasks[token] = nil
            if self.sources[token] != nil {
                self.states[token] = outcome
                if case .ready(let info) = outcome { self.onReady?(info) }
            }
            await self.leaveIfIdle()
        }
    }

    private func leaveIfIdle() async {
        if tasks.isEmpty, pendingCancels == 0 { await hold.leave() }
    }

    private func upload(_ source: UploadSource, token: UploadToken) async -> UploadState {
        let described = await Self.describeOffMain(source)
        guard let size = described.size else { return .failed(.unreadable) }
        guard size <= AttachmentLimits.maxFileBytes else { return .failed(.tooLarge) }
        guard let reader = try? await Self.open(source) else { return .failed(.unreadable) }
        defer { reader.close() }
        await hold.join()
        guard let transport = transport() else { return .failed(.connectionLost) }
        let outcome = await transfer(reader, described: described, size: size, token: token, over: transport)
        uploadIDs[token] = nil
        return outcome
    }

    private func transfer(
        _ reader: SourceReader, described: Described, size: Int64, token: UploadToken, over transport: any AttachmentTransport
    ) async -> UploadState {
        do {
            try Task.checkCancellation()
            let id = try await begin(transport, name: described.name, mimeType: described.mimeType, size: size)
            if Task.isCancelled {
                // `cancel` ran before the id was known.
                sendCancel(id, over: transport)
                return .failed(.connectionLost)
            }
            uploadIDs[token] = id
            var offset: Int64 = 0
            while offset < size {
                try Task.checkCancellation()
                let bytes = try await readChunk(reader, at: offset, length: min(Int64(AttachmentLimits.chunkBytes), size - offset))
                try await transport.sendAttachmentChunk(UploadChunk(uploadID: id, offset: UInt64(offset), bytes: bytes))
                offset += Int64(bytes.count)
                if sources[token] != nil { states[token] = .uploading(Double(offset) / Double(max(size, 1))) }
            }
            try Task.checkCancellation()
            return .ready(try await transport.finishAttachment(id))
        } catch is CancellationError {
            return .failed(.connectionLost)
        } catch let error as ProtocolError {
            return .failed(error.code == .attachmentTooLarge ? .tooLarge : .refused(error.message))
        } catch is ReadFailure {
            if let id = uploadIDs[token] { sendCancel(id, over: transport) }
            return .failed(.unreadable)
        } catch {
            // Anything else from the transport is the link (the daemon discards a cut upload with its connection).
            return .failed(.connectionLost)
        }
    }

    /// `attachment.begin`; a remote daemon that has no topic for this connection (`notSubscribed`) gets one `sub`, then one
    /// retry. Runs in a task of its own so a `cancel` meanwhile still gets the id back (and can cancel the upload).
    private func begin(_ transport: any AttachmentTransport, name: String, mimeType: String, size: Int64) async throws -> UInt32 {
        try await Task {
            do {
                return try await transport.beginAttachment(agent: self.agentID, name: name, mimeType: mimeType, size: size)
            } catch let error as ProtocolError where error.code == .notSubscribed {
                await self.hold.rejoin()
                return try await transport.beginAttachment(agent: self.agentID, name: name, mimeType: mimeType, size: size)
            }
        }.value
    }

    private func sendCancel(_ id: UInt32) {
        guard let transport = transport() else { return }
        sendCancel(id, over: transport)
    }

    private func sendCancel(_ id: UInt32, over transport: any AttachmentTransport) {
        pendingCancels += 1
        Task {
            try? await transport.cancelAttachment(id)
            pendingCancels -= 1
            await leaveIfIdle()
        }
    }

    private struct ReadFailure: Error {}

    private func readChunk(_ reader: SourceReader, at offset: Int64, length: Int64) async throws -> Data {
        do { return try await Self.read(reader, at: offset, length: length) } catch { throw ReadFailure() }
    }

    @concurrent private static func describeOffMain(_ source: UploadSource) async -> Described { describe(source) }

    @concurrent private static func open(_ source: UploadSource) async throws -> SourceReader { try SourceReader(source) }

    @concurrent private static func read(_ reader: SourceReader, at offset: Int64, length: Int64) async throws -> Data {
        try reader.read(at: offset, length: length)
    }
}

/// One upload's source, open for its whole run (a file's handle is closed on every exit path). Used by one task, one
/// read at a time (each awaited before the next), so no locking.
private final class SourceReader: @unchecked Sendable {
    private let source: UploadSource
    private var handle: FileHandle?

    init(_ source: UploadSource) throws {
        self.source = source
        if case .file(let url) = source { handle = try FileHandle(forReadingFrom: url) }
    }

    /// `length` bytes at `offset`; a short read (the file changed) throws.
    func read(at offset: Int64, length: Int64) throws -> Data {
        switch source {
        case .data(let data, _, _):
            return data.subdata(in: Int(offset)..<Int(offset + length))
        case .file:
            guard let handle else { throw CocoaError(.fileReadUnknown) }
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: Int(length)), data.count == Int(length) else { throw CocoaError(.fileReadUnknown) }
            return data
        }
    }

    func close() {
        try? handle?.close()
        handle = nil
    }
}

/// Per host: one `AttachmentUploads` per agent, kept until the agent is gone (`retain`).
@MainActor
public final class AttachmentUploadsRegistry {
    private let make: @MainActor (AgentID) -> AttachmentUploads
    private var byAgent: [AgentID: AttachmentUploads] = [:]

    public init(make: @escaping @MainActor (AgentID) -> AttachmentUploads) { self.make = make }

    /// Every upload that becomes ready tells `previews` (a cached `.missing` for that agent and id is stale then).
    init(previews: AttachmentPreviews?, make: @escaping @MainActor (AgentID) -> AttachmentUploads) {
        self.make = { [weak previews] agent in
            let uploads = make(agent)
            uploads.onReady = { [weak previews] info in previews?.noteStored(info.id, agent: agent) }
            return uploads
        }
    }

    public convenience init(store: DaemonStore, previews: AttachmentPreviews? = nil) {
        self.init(previews: previews) { agent in
            AttachmentUploads(agent: agent, transport: { store.client }, topic: SessionTopic(store, session: { store.sessionID(forAgent: agent) }))
        }
    }

    public func uploads(for agent: AgentID) -> AttachmentUploads {
        if let existing = byAgent[agent] { return existing }
        let made = make(agent)
        byAgent[agent] = made
        return made
    }

    /// Drops (and cancels the uploads of) every agent not in `agents`.
    public func retain(_ agents: Set<AgentID>) {
        for (agent, uploads) in byAgent where !agents.contains(agent) {
            for token in Array(uploads.states.keys) { uploads.cancel(token) }
            byAgent[agent] = nil
        }
    }
}
