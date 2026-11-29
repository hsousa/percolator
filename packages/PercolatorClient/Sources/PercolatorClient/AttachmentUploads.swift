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

/// What an image upload knows about its sizes (#271): the source's, and each preset's that changes it.
public struct UploadImage: Hashable, Sendable {
    public struct Size: Hashable, Sendable {
        public var width: Int
        public var height: Int
        /// nil until encoded (the chosen preset before upload, the others once it is done).
        public var bytes: Int64?
        public init(width: Int, height: Int, bytes: Int64?) {
            self.width = width
            self.height = height
            self.bytes = bytes
        }
    }

    public var original: Size
    /// Presets that change the image; any other leaves it `original`.
    public var resized: [ImageSizePreset: Size]

    public init(original: Size, resized: [ImageSizePreset: Size]) {
        self.original = original
        self.resized = resized
    }

    public func size(for preset: ImageSizePreset) -> Size { resized[preset] ?? original }
}

/// One agent's attachment uploads (`attachment.begin` → chunks → `finish`), owned per host by `AttachmentUploadsRegistry`
/// so they outlive the composer. The only client code that reads files: the ones the person picked, pasted or dropped.
@MainActor @Observable
public final class AttachmentUploads {
    typealias Described = (name: String, mimeType: String, kind: AttachmentKind, size: Int64?)

    public private(set) var states: [UploadToken: UploadState] = [:]
    /// The sizes of each image upload (#271): pixels from its first run's probe, bytes as presets get encoded; absent for
    /// files and images ImageIO can't read.
    public private(set) var images: [UploadToken: UploadImage] = [:]
    /// The size each upload is sent at (`ImageResizer`); `.original` sends the source as it is.
    public private(set) var presets: [UploadToken: ImageSizePreset] = [:]
    /// Called when an upload becomes `.ready`; the registry wires it to `AttachmentPreviews.noteStored`.
    @ObservationIgnored var onReady: (@MainActor (AttachmentInfo) -> Void)?
    /// The encoder of the chosen preset (tests make it fail).
    @ObservationIgnored var resizer: @Sendable (ImageInput, ImageSizePreset) async -> ImageResizer.Resized? = {
        await ImageResizer.resized($0, to: $1)
    }
    public let agentID: AgentID
    /// Set: `agentID` is a New Session draft's pending core agent of this project (#908, ADR 0021), not an existing agent.
    public private(set) var projectID: ProjectID?
    @ObservationIgnored private let transport: @MainActor () -> (any AttachmentTransport)?
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var sources: [UploadToken: UploadSource] = [:]
    @ObservationIgnored private var tasks: [UploadToken: Task<Void, Never>] = [:]
    /// Each token's current run: a run replaced by `resize` writes nothing back.
    @ObservationIgnored private var runs: [UploadToken: Int] = [:]
    /// The daemon's id of each upload between `begin` and its end, for `cancel`.
    @ObservationIgnored private var uploadIDs: [UploadToken: UInt32] = [:]
    /// `attachment.cancel` requests still unanswered: the topic is held until they are (a remote daemon refuses them without it).
    @ObservationIgnored private var pendingCancels = 0
    /// Callers of `quiesce` waiting for `pendingCancels` to reach 0.
    @ObservationIgnored private var quiescers: [CheckedContinuation<Void, Never>] = []
    /// A `relocate` in progress: uploads begin only once it is done (their dir is where it moves it).
    @ObservationIgnored private var relocating: Task<Void, Never>?

    public init(
        agent: AgentID, pendingIn project: ProjectID? = nil, transport: @escaping @MainActor () -> (any AttachmentTransport)?,
        topic: SessionTopic? = nil
    ) {
        agentID = agent
        projectID = project
        self.transport = transport
        hold = TopicHold(topic)
    }

    /// Uploads `source`; an image is first resized to `imageSize` (`images` keeps what each preset makes of it).
    public func start(_ source: UploadSource, imageSize: ImageSizePreset = .original) -> UploadToken {
        let token = UploadToken()
        sources[token] = source
        presets[token] = imageSize
        run(token)
        return token
    }

    /// Uploads a failed one again from the source (a file is read anew: `.unreadable` if it is gone).
    public func retry(_ token: UploadToken) {
        guard case .failed? = states[token], sources[token] != nil, tasks[token] == nil else { return }
        run(token)
    }

    /// Sends the upload again at `preset` from its source (#271): a run in flight is stopped and its daemon upload cancelled.
    /// False (nothing changes) when the source is gone (a relaunch keeps none).
    @discardableResult
    public func resize(_ token: UploadToken, to preset: ImageSizePreset) -> Bool {
        guard sources[token] != nil else { return false }
        tasks.removeValue(forKey: token)?.cancel()
        if let id = uploadIDs.removeValue(forKey: token) { sendCancel(id) }
        presets[token] = preset
        run(token)
        return true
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
        images[token] = nil
        presets[token] = nil
        runs[token] = nil
    }

    /// A pending draft switched project (#908): the uploads in flight are stopped and cancelled (the daemon refuses a move
    /// while one is open), `move` (`attachment.movePending`) runs, then they start again under `project`; finished ones
    /// stay as they are. A `move` that throws leaves the project as it was and the stopped uploads stopped (the caller
    /// drops the items). Uploads started meanwhile wait for it.
    @discardableResult
    public func relocate(to project: ProjectID, move: @escaping @MainActor () async throws -> Void) -> Task<Void, any Error> {
        let previous = relocating
        var stopped: [Task<Void, Never>] = []
        let inFlight = tasks.keys.filter { tasks[$0] != nil }
        for token in inFlight {
            runs[token, default: 0] += 1 // the stopped run writes nothing back
            if let task = tasks.removeValue(forKey: token) {
                task.cancel()
                stopped.append(task)
            }
            if let id = uploadIDs.removeValue(forKey: token) { sendCancel(id) }
        }
        let (gate, open) = AsyncStream<Void>.makeStream()
        relocating = Task { for await _ in gate {} }
        let mine = relocating
        return Task { [weak self] in
            defer {
                open.finish()
                if let self, self.relocating == mine { self.relocating = nil }
            }
            await previous?.value
            for task in stopped { await task.value }
            await self?.quiesce()
            try await move()
            guard let self else { return }
            self.projectID = project
            for token in inFlight where self.sources[token] != nil { self.run(token) }
        }
    }

    /// Returns once no `attachment.cancel` is unanswered.
    private func quiesce() async {
        guard pendingCancels > 0 else { return }
        await withCheckedContinuation { quiescers.append($0) }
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
        let run = runs[token, default: 0] + 1
        runs[token] = run
        states[token] = .uploading(0)
        tasks[token] = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.upload(source, token: token, run: run)
            guard self.runs[token] == run else {
                // Replaced by `resize` (the new run owns the token) or cancelled (forgotten).
                await self.leaveIfIdle()
                return
            }
            self.tasks[token] = nil
            if self.sources[token] != nil {
                self.states[token] = outcome
                if case .ready(let info) = outcome {
                    self.onReady?(info)
                    self.measureRest(token)
                }
            }
            await self.leaveIfIdle()
        }
    }

    private func leaveIfIdle() async {
        if tasks.isEmpty, pendingCancels == 0 { await hold.leave() }
    }

    private func upload(_ original: UploadSource, token: UploadToken, run: Int) async -> UploadState {
        let source = await prepared(original, token: token, run: run)
        guard runs[token] == run, !Task.isCancelled else { return .failed(.connectionLost) }
        let described = await Self.describeOffMain(source)
        guard let size = described.size else { return .failed(.unreadable) }
        guard size <= AttachmentLimits.maxFileBytes else { return .failed(.tooLarge) }
        guard let reader = try? await Self.open(source) else { return .failed(.unreadable) }
        defer { reader.close() }
        await hold.join()
        await relocating?.value
        guard let transport = transport() else { return .failed(.connectionLost) }
        let outcome = await transfer(reader, described: described, size: size, token: token, run: run, over: transport)
        if runs[token] == run { uploadIDs[token] = nil }
        return outcome
    }

    /// `original` at the token's preset. The first run probes an image (`images`: pixel sizes of every preset from the
    /// header, no decode); only the chosen preset is encoded, and only when it changes the image. Anything that isn't a
    /// resizable image goes as it is.
    private func prepared(_ original: UploadSource, token: UploadToken, run: Int) async -> UploadSource {
        let preset = presets[token] ?? .original
        if images[token] == nil {
            guard let image = await Self.probe(original) else { return original }
            if runs[token] == run { images[token] = image }
        }
        guard images[token]?.resized[preset] != nil else { return original }
        guard let resized = await resizer(Self.input(original), preset) else {
            // The original goes: the preset's measure would claim otherwise.
            if runs[token] == run, !Task.isCancelled { images[token]?.resized[preset] = nil }
            return original
        }
        if runs[token] == run {
            images[token]?.resized[preset] = UploadImage.Size(width: resized.width, height: resized.height, bytes: Int64(resized.data.count))
        }
        let name = switch original {
        case .file(let url): url.lastPathComponent
        case .data(_, let name, _): name
        }
        return .data(resized.data, name: ImageResizer.fileName(name, for: resized.mimeType), mimeType: resized.mimeType)
    }

    /// The bytes of the presets not measured yet (the Size menu's labels), once the upload is done, off the main actor.
    private func measureRest(_ token: UploadToken) {
        guard let source = sources[token], let image = images[token] else { return }
        let missing = image.resized.filter { $0.value.bytes == nil }.map(\.key)
        guard !missing.isEmpty else { return }
        Task { [weak self] in
            let measured = await Self.measure(source, presets: missing)
            guard let self, self.sources[token] != nil else { return }
            for (preset, size) in measured where self.images[token]?.resized[preset]?.bytes == nil {
                self.images[token]?.resized[preset] = size
            }
        }
    }

    nonisolated static func input(_ source: UploadSource) -> ImageInput {
        switch source {
        case .file(let url): .file(url)
        case .data(let data, _, _): .data(data)
        }
    }

    /// An image source's pixel size and each preset's that changes it, bytes unknown (nil: not an image ImageIO reads).
    @concurrent static func probe(_ source: UploadSource) async -> UploadImage? {
        let described = describe(source)
        guard described.kind == .image, let size = described.size, let probe = ImageResizer.probe(input(source)) else { return nil }
        var resized: [ImageSizePreset: UploadImage.Size] = [:]
        for preset in ImageSizePreset.allCases where probe.resizable {
            guard let edge = preset.longEdge, edge < max(probe.width, probe.height) else { continue }
            let fitted = ImageResizer.fitted(width: probe.width, height: probe.height, longEdge: edge)
            resized[preset] = UploadImage.Size(width: fitted.width, height: fitted.height, bytes: nil)
        }
        return UploadImage(original: UploadImage.Size(width: probe.width, height: probe.height, bytes: size), resized: resized)
    }

    /// `presets` encoded (one decode), as sizes.
    @concurrent static func measure(_ source: UploadSource, presets: [ImageSizePreset]) async -> [ImageSizePreset: UploadImage.Size] {
        ImageResizer.resizeAll(input(source), presets: presets)
            .mapValues { UploadImage.Size(width: $0.width, height: $0.height, bytes: Int64($0.data.count)) }
    }

    private func transfer(
        _ reader: SourceReader, described: Described, size: Int64, token: UploadToken, run: Int, over transport: any AttachmentTransport
    ) async -> UploadState {
        do {
            try Task.checkCancellation()
            let id = try await begin(transport, name: described.name, mimeType: described.mimeType, size: size)
            if Task.isCancelled {
                // `cancel` (or `resize`, which cancels this run) ran before the id was known.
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
                if sources[token] != nil, runs[token] == run { states[token] = .uploading(Double(offset) / Double(max(size, 1))) }
            }
            try Task.checkCancellation()
            return .ready(try await transport.finishAttachment(id))
        } catch is CancellationError {
            return .failed(.connectionLost)
        } catch let error as ProtocolError {
            return .failed(error.code == .attachmentTooLarge ? .tooLarge : .refused(error.message))
        } catch is ReadFailure {
            if runs[token] == run, let id = uploadIDs[token] { sendCancel(id, over: transport) }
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
                return try await transport.beginAttachment(
                    agent: self.agentID, name: name, mimeType: mimeType, size: size, projectID: self.projectID)
            } catch let error as ProtocolError where error.code == .notSubscribed {
                await self.hold.rejoin()
                return try await transport.beginAttachment(
                    agent: self.agentID, name: name, mimeType: mimeType, size: size, projectID: self.projectID)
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
            if pendingCancels == 0 {
                let waiting = quiescers
                quiescers = []
                for waiter in waiting { waiter.resume() }
            }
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
