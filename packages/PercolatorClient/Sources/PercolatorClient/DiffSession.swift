import Foundation
import Observation
import PercolatorProtocol

/// What `DiffSession` and `CommitDiffSource` need from a daemon connection. `DaemonClient` is the real one; tests script
/// their own.
public protocol DiffConnection: Sendable {
    func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>)
    func diffFile(session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile
    func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob
    func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary
    func unsubscribe(diff: SessionID, scope: DiffScope) async throws
}

extension DaemonClient: DiffConnection {
    public func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        try await subscribe(diff: diff, scope: scope)
    }
}

/// A session's live diff in one scope (#1154), the key a `DiffSessionRegistry` shares it by.
public struct DiffSessionKey: Hashable, Sendable {
    public let session: SessionID
    public let scope: DiffScope

    public init(_ session: SessionID, scope: DiffScope = .session) {
        self.session = session
        self.scope = scope
    }
}

/// One session's live diff in one scope as a view model: follows the daemon's summary stream, resubscribes after a lost
/// connection, and fetches a file's hunks on demand (again when its hash changes). Share one per session and scope
/// (`DiffSessionRegistry`): a connection holds one diff subscription per session and scope.
@MainActor @Observable
public final class DiffSession: DiffSource {
    public typealias Phase = DiffPhase

    public let sessionID: SessionID
    /// What the diff covers (#1154): since the session started, or the work tree against `HEAD`.
    public let scope: DiffScope
    public private(set) var summary: DiffSummary?
    public private(set) var phase: Phase = .loading
    /// Hunks fetched so far, by path; an entry is current only while its hash matches the summary's.
    public private(set) var files: [String: DiffFile] = [:]
    public private(set) var failure: String?

    @ObservationIgnored private let provider: @MainActor () -> (any DiffConnection)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Fetches in flight, by path and hash: a newer hash is fetched even while an older one is still running.
    @ObservationIgnored private var loading: Set<String> = []
    /// The session's topic, held from the first subscribe until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold
    /// Most cached blob bytes (#1153).
    public static let defaultBlobBudget = DiffBlobCache.defaultBudget
    /// Blob answers whose file hash is still the summary's.
    @ObservationIgnored private var blobs: DiffBlobCache

    private var target: DiffTarget { .live(scope) }

    public init(
        session: SessionID,
        scope: DiffScope = .session,
        source: @escaping @MainActor () -> (any DiffConnection)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil,
        blobBudget: Int = DiffSession.defaultBlobBudget
    ) {
        blobs = DiffBlobCache(budget: blobBudget)
        sessionID = session
        self.scope = scope
        provider = source
        self.backoff = backoff
        self.sleep = sleep
        hold = TopicHold(topic)
    }

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Stops following and unsubscribes, so the daemon stops watching when nobody else is; then leaves the topic.
    public func stop() async {
        let running = task
        running?.cancel()
        await running?.value
        task = nil
        guard running != nil else { return }
        if let source = provider() { try? await source.unsubscribe(diff: sessionID, scope: scope) }
        await hold.leave()
    }

    /// Fetches `path`'s hunks unless the current ones match the summary's hash. A file that has no changes any more
    /// (the summary moved on) is not an error.
    public func load(_ path: String) async {
        guard let entry = summary?.files.first(where: { $0.path == path }) else { return }
        let key = "\(entry.hash)\u{0}\(path)"
        if files[path]?.hash == entry.hash || loading.contains(key) { return }
        guard let source = provider() else { return }
        loading.insert(key)
        defer { loading.remove(key) }
        do {
            let file = try await source.diffFile(session: sessionID, path: path, target: target)
            // Only keep what still belongs to the summary: it may have moved on while the request ran.
            guard summary?.files.first(where: { $0.path == path })?.hash == file.hash else { return }
            files[path] = file
            failure = nil
        } catch is CancellationError {
            return
        } catch let error as ProtocolError where error.code == .notFound {
            return
        } catch {
            failure = (error as? ProtocolError)?.message ?? String(describing: error)
        }
    }

    /// Asks `diff.blob` once per file hash and side; a size-only ask is answered from bytes already here. Cached answers
    /// stay within `blobBudget` bytes (oldest dropped) and go when their file's hash changes.
    public func blob(_ path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob? {
        guard let hash = summary?.files.first(where: { $0.path == path })?.hash else { return nil }
        if let cached = blobs.answer(path: path, hash: hash, side: side, sizeOnly: sizeOnly) { return cached }
        guard let source = provider() else { throw ClientError.connectionClosed }
        let answer: DiffBlob
        do {
            answer = try await source.diffBlob(session: sessionID, path: path, side: side, sizeOnly: sizeOnly, target: target)
        } catch let error as ProtocolError where error.code == .notFound {
            return nil
        }
        // Kept only while it still belongs to the summary: it may have moved on while the request ran.
        if summary?.files.first(where: { $0.path == path })?.hash == hash { blobs.remember(answer, hash: hash, sizeOnly: sizeOnly) }
        return answer
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            // Remote daemons admit the stream only once the session's topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let (first, events) = try await source.follow(diff: sessionID, scope: scope)
                    attempt = 0
                    apply(first)
                    phase = .live
                    for await next in events { apply(next) }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    // The connection lost (or never got) the topic: join again, then retry after the backoff.
                    await hold.rejoin()
                } catch let error as ProtocolError where [.notAGitRepo, .notFound, .invalidRequest].contains(error.code) {
                    phase = .unavailable(error.message)
                    return
                } catch {
                    // Fall through to the backoff below.
                }
            }
            if Task.isCancelled { return }
            phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    private func apply(_ next: DiffSummary) {
        summary = next
        let live = Set(next.files.map(\.path))
        files = files.filter { live.contains($0.key) }
        blobs.keep(next.files)
    }
}
