import Foundation
import Observation
import PercolatorProtocol

/// What `DiffSession` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol DiffConnection: Sendable {
    func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>)
    func diffFile(session: SessionID, path: String) async throws -> DiffFile
    func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob
    func unsubscribe(diff: SessionID) async throws
}

extension DaemonClient: DiffConnection {
    public func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        try await subscribe(diff: diff)
    }
}

/// One session's diff as a view model: follows the daemon's summary stream, resubscribes after a lost connection, and
/// fetches a file's hunks on demand (again when its hash changes). Share one per session (`DiffSessionRegistry`): a
/// connection holds one diff subscription per session.
@MainActor @Observable
public final class DiffSession: DiffSource {
    public typealias Phase = DiffPhase

    public let sessionID: SessionID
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
    public static let defaultBlobBudget = 32 << 20
    @ObservationIgnored private let blobBudget: Int
    /// Blob answers by `BlobKey`, oldest first in `blobOrder`; only those whose file hash is still the summary's.
    @ObservationIgnored private var blobs: [BlobKey: DiffBlob] = [:]
    @ObservationIgnored private var blobOrder: [BlobKey] = []
    @ObservationIgnored private var blobBytes = 0

    /// One cached answer: a size-only one never stands in for the bytes.
    private struct BlobKey: Hashable {
        let path: String
        let hash: String
        let side: DiffBlobSide
        let sizeOnly: Bool
    }

    public init(
        session: SessionID,
        source: @escaping @MainActor () -> (any DiffConnection)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil,
        blobBudget: Int = DiffSession.defaultBlobBudget
    ) {
        self.blobBudget = blobBudget
        sessionID = session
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
        if let source = provider() { try? await source.unsubscribe(diff: sessionID) }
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
            let file = try await source.diffFile(session: sessionID, path: path)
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
        let full = BlobKey(path: path, hash: hash, side: side, sizeOnly: false)
        if let cached = blobs[full] { return sizeOnly ? Self.sizeOnly(cached) : cached }
        let key = sizeOnly ? BlobKey(path: path, hash: hash, side: side, sizeOnly: true) : full
        if let cached = blobs[key] { return cached }
        guard let source = provider() else { throw ClientError.connectionClosed }
        let answer: DiffBlob
        do {
            answer = try await source.diffBlob(session: sessionID, path: path, side: side, sizeOnly: sizeOnly)
        } catch let error as ProtocolError where error.code == .notFound {
            return nil
        }
        // Kept only while it still belongs to the summary: it may have moved on while the request ran.
        if summary?.files.first(where: { $0.path == path })?.hash == hash { remember(answer, as: key) }
        return answer
    }

    private static func sizeOnly(_ blob: DiffBlob) -> DiffBlob {
        DiffBlob(sessionID: blob.sessionID, path: blob.path, side: blob.side, size: blob.size, data: nil)
    }

    private func remember(_ blob: DiffBlob, as key: BlobKey) {
        let bytes = blob.data?.count ?? 0
        guard bytes <= blobBudget, blobs[key] == nil else { return }
        blobs[key] = blob
        blobOrder.append(key)
        blobBytes += bytes
        while blobBytes > blobBudget, !blobOrder.isEmpty { forget(blobOrder[0]) }
    }

    private func forget(_ key: BlobKey) {
        blobBytes -= blobs.removeValue(forKey: key)?.data?.count ?? 0
        blobOrder.removeAll { $0 == key }
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            // Remote daemons admit the stream only once the session's topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let (first, events) = try await source.follow(diff: sessionID)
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
        let hashes = Dictionary(next.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { first, _ in first })
        for key in blobOrder where hashes[key.path] != key.hash { forget(key) }
    }
}
