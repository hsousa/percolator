import Foundation
import Observation
import PercolatorProtocol

/// A preview tab's file: the session and the path as the tab stores it (`PreviewTab.path`).
public struct FilePreviewKey: Hashable, Sendable {
    public let session: SessionID
    public let path: String

    public init(session: SessionID, path: String) {
        self.session = session
        self.path = path
    }
}

/// One previewed file as a view model (#476, ADR 0004): follows it (`files.watch`) and reads it again on each change,
/// keeping the last content meanwhile. Images and PDFs too big for one answer are assembled from `files.readRange`
/// chunks. Share one per file (`FilePreviewRegistry`): a connection holds one watch per (session, path).
@MainActor @Observable
public final class FilePreviewSession {
    /// What the newest successful read found.
    public enum Content: Equatable, Sendable {
        /// The whole text, or its first `FileContent.maxTextBytes` when `truncated`.
        case text(String, truncated: Bool, size: Int64)
        /// An image or PDF, whole (one answer or assembled from chunks); `type` is the daemon's MIME type.
        case bytes(Data, type: String, size: Int64)
        /// Audio or video, never read here: a player asks `mediaReader(for:)` for the parts it needs.
        case media(MediaFile)
        /// Not text and not an image, PDF or media the daemon recognised.
        case binary(size: Int64)
        /// An image or PDF over `FileChunk.maxFileBytes`.
        case tooLarge(size: Int64)

        public var size: Int64 {
            switch self {
            case .text(_, _, let size), .bytes(_, _, let size), .binary(let size), .tooLarge(let size): size
            case .media(let file): file.size
            }
        }
    }

    public enum Phase: Equatable, Sendable {
        /// Following, nothing read yet.
        case loading
        /// Following: changes are read as they happen.
        case live
        /// Connection lost; the last content stays until the next follow reads again.
        case reconnecting
        /// The daemon refused the watch (archived session, too many followed files, outside the read scope): read once,
        /// no following, no retrying.
        case notLive(String)
    }

    /// `failure`'s message when a chunked read kept finding a changed file.
    public static let unstableMessage = "The file kept changing while it was read."
    /// `failure`'s message when the one read of a preview that can't follow was lost.
    public static let unreadMessage = "The file couldn't be read. Check the connection and try again."
    /// Chunked reads started over (the file changed between two chunks) before giving up with `unstableMessage`.
    static let maxChunkRestarts = 3

    public let key: FilePreviewKey
    public private(set) var content: Content?
    /// The newest read's refusal (`notFound` with no content yet, `outsideWorkspace`, `permissionDenied`, ...); nil
    /// once a read succeeds. A lost connection is never a failure.
    public private(set) var failure: ProtocolError?
    /// The file is gone; `content` is what it held last.
    public private(set) var isDeleted = false
    public private(set) var phase: Phase = .loading
    /// +1 for each content a read stored (views reload, keeping their scroll position).
    public private(set) var revision = 0

    @ObservationIgnored private let provider: @MainActor () -> (any FilePreviewSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let chunkLength: Int
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Reads, one after another (the follow's and Retry's).
    @ObservationIgnored private var readTail: Task<Void, Never>?
    /// Bumped by `stop`: a read finishing after it stores nothing.
    @ObservationIgnored private var generation = 0
    /// Set by `stop`: Retry reads nothing after it.
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private let mediaLink: MediaReadLink

    public init(
        key: FilePreviewKey,
        source: @escaping @MainActor () -> (any FilePreviewSource)?,
        backoff: Backoff = .standard,
        clock: any Clock<Duration> = ContinuousClock(),
        chunkLength: Int = FileChunk.maxLength,
        topic: SessionTopic? = nil
    ) {
        self.key = key
        provider = source
        self.backoff = backoff
        self.clock = clock
        self.chunkLength = max(1, min(chunkLength, FileChunk.maxLength))
        hold = TopicHold(topic)
        mediaLink = MediaReadLink { source() }
    }

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Stops following and unwatches, then leaves the topic. Nothing read after this is stored.
    public func stop() async {
        stopped = true
        generation += 1
        mediaLink.end()
        let running = task
        running?.cancel()
        await running?.value
        task = nil
        guard running != nil else { return }
        if let source = provider() { try? await source.unwatch(file: key.path, in: key.session) }
        await hold.leave()
    }

    /// Follows again (a session unarchived: the daemon ended its watch without a word, or refused it), keeping the content
    /// meanwhile. Nothing after `stop`.
    public func restart() {
        guard !stopped else { return }
        let running = task
        running?.cancel()
        task = nil
        start(after: running)
    }

    /// Reads the file again (a failure's Retry).
    public func reload() {
        Task.immediate { [weak self] in
            guard let self, !stopped, let source = provider() else { return }
            await read(source)
        }
    }

    /// The file's bytes, whole (Save… of a remote file): chunk by chunk up to `FileChunk.maxFileBytes`; `fileTooLarge`
    /// past it.
    public func fullBytes() async throws -> Data {
        guard let source = provider() else { throw ClientError.connectionClosed }
        return try await Self.assemble(key, from: source, chunkLength: chunkLength)
    }

    /// Reads parts of `file`, this preview's `.media` content (#1572). Reads wait out a lost connection and end with
    /// `CancellationError` once the preview stopped.
    public func mediaReader(for file: MediaFile) -> MediaFileReader {
        if !stopped { mediaLink.refresh() }
        return MediaFileReader(key: key, file: file, backoff: backoff, clock: clock, link: mediaLink)
    }

    /// Reads again after a player met another version than `file`; whether something else is there now.
    public func rereadMedia(after file: MediaFile) async -> Bool {
        if !stopped, let source = provider() { await read(source) }
        return content != .media(file)
    }

    // MARK: Following

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let changes = try await source.follow(file: key.path, in: key.session)
                    attempt = 0
                    phase = .live
                    // A (re)follow may have missed changes: read now, then on each change. Reading inside the loop
                    // lets changes that arrive meanwhile wait in the stream's small buffer: a burst costs one more read.
                    await read(source)
                    for await change in changes {
                        if Task.isCancelled { return }
                        if change == .deleted {
                            markGone()
                        } else {
                            await read(source)
                        }
                    }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    await hold.rejoin()
                } catch let error as ProtocolError where error.code != .internalError {
                    // A refusal the daemon will repeat: show what one read finds, without following.
                    phase = .notLive(error.message)
                    await read(source)
                    // Nothing follows to read again: a lost read must leave a failure with Retry, not a spinner.
                    if content == nil, failure == nil, !Task.isCancelled {
                        failure = ProtocolError(code: .internalError, message: Self.unreadMessage)
                    }
                    return
                } catch {
                    // Fall through to the backoff below.
                }
            }
            if Task.isCancelled { return }
            phase = .reconnecting
            attempt += 1
            do { try await clock.sleep(for: backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    // MARK: Reading

    /// One read, after any still running (so answers land in request order).
    private func read(_ source: any FilePreviewSource) async {
        let previous = readTail
        let current = generation
        let next = Task { @MainActor [key, chunkLength] in
            await previous?.value
            guard current == self.generation else { return }
            let outcome: Result<Content, any Error>
            do {
                outcome = .success(try await Self.content(key, from: source, chunkLength: chunkLength))
            } catch {
                outcome = .failure(error)
            }
            guard current == self.generation else { return }
            self.store(outcome)
        }
        readTail = next
        // Cancelling the caller (`stop`, `restart`) cancels the read: a hung request or a long chunked read is never waited out.
        await withTaskCancellationHandler { await next.value } onCancel: { next.cancel() }
    }

    private func store(_ outcome: Result<Content, any Error>) {
        switch outcome {
        case .success(let content):
            self.content = content
            failure = nil
            isDeleted = false
            revision += 1
        case .failure(let error as ProtocolError) where error.code == .notFound:
            markGone(error)
        case .failure(let error as ProtocolError) where error.code == .internalError && content != nil:
            // Transient (the read deadline, a file that kept changing): the last content stays until the next change.
            break
        case .failure(let error as ProtocolError):
            content = nil
            isDeleted = false
            failure = error
        case .failure:
            // A lost connection: the next follow reads again.
            break
        }
    }

    /// Deleted: the last content stays under a banner; with none, the preview says the file isn't there.
    private func markGone(_ error: ProtocolError = ProtocolError(code: .notFound, message: "The file doesn't exist.")) {
        if content == nil {
            failure = error
        } else {
            isDeleted = true
        }
    }

    /// `files.read`, then chunks for an image or PDF too big for one answer.
    static func content(_ key: FilePreviewKey, from source: any FileReadSource, chunkLength: Int) async throws -> Content {
        switch try await source.readFile(session: key.session, path: key.path) {
        case let .text(text, truncated, size):
            return .text(text, truncated: truncated, size: size)
        case let .image(data, type, size):
            return .bytes(data, type: type, size: size)
        case let .binary(size):
            return .binary(size: size)
        case let .media(type, size, version):
            return .media(MediaFile(type: type, size: size, version: version))
        case let .oversized(type, size):
            do {
                let data = try await assemble(key, from: source, chunkLength: chunkLength)
                return .bytes(data, type: type, size: Int64(data.count))
            } catch let error as ProtocolError where error.code == .fileTooLarge {
                return .tooLarge(size: size)
            }
        }
    }

    /// The whole file from `files.readRange` chunks. A chunk of another version (the file changed between two chunks),
    /// an overshoot or an early empty chunk starts over, up to `maxChunkRestarts` times.
    static func assemble(_ key: FilePreviewKey, from source: any FileReadSource, chunkLength: Int) async throws -> Data {
        var restarts = 0
        while true {
            try Task.checkCancellation()
            if let data = try await assembleOnce(key, from: source, chunkLength: chunkLength) { return data }
            restarts += 1
            guard restarts <= maxChunkRestarts else { throw ProtocolError(code: .internalError, message: unstableMessage) }
        }
    }

    /// nil: the file changed under the read.
    private static func assembleOnce(_ key: FilePreviewKey, from source: any FileReadSource, chunkLength: Int) async throws -> Data? {
        var data = Data()
        var version: String?
        var total: Int64?
        repeat {
            try Task.checkCancellation()
            let chunk = try await source.readFileRange(session: key.session, path: key.path, offset: data.count, length: chunkLength)
            guard chunk.total >= 0, chunk.total <= Int64(FileChunk.maxFileBytes) else {
                throw ProtocolError(code: .fileTooLarge, message: "The file is too large to preview.")
            }
            if let version, version != chunk.version || total != chunk.total { return nil }
            version = chunk.version
            total = chunk.total
            let remaining = Int(chunk.total) - data.count
            if chunk.data.count > remaining || (chunk.data.isEmpty && remaining > 0) { return nil }
            data.append(chunk.data)
        } while Int64(data.count) < total ?? 0
        return data
    }
}

extension FilePreviewSession: FollowingSession {}

public typealias FilePreviewRegistry = RefCountedSessions<FilePreviewKey, FilePreviewSession>

extension RefCountedSessions where Key == FilePreviewKey, Session == FilePreviewSession {
    /// Previews that follow `store`'s current connection, each holding its session's topic while it runs. No warm
    /// capacity: a closed preview stops following at once (the daemon caps watches per connection).
    public convenience init(store: DaemonStore) {
        self.init { key in FilePreviewSession(key: key, source: { store.client }, topic: SessionTopic(store, session: key.session)) }
    }
}
