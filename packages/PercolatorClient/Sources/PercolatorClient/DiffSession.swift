import Foundation
import Observation
import PercolatorProtocol

/// What `DiffSession` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol DiffSource: Sendable {
    func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>)
    func diffFile(session: SessionID, path: String) async throws -> DiffFile
    func unsubscribe(diff: SessionID) async throws
}

extension DaemonClient: DiffSource {
    public func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        try await subscribe(diff: diff)
    }
}

/// One session's diff as a view model: follows the daemon's summary stream, resubscribes after a lost connection, and
/// fetches a file's hunks on demand (again when its hash changes). Share one per session (`DiffSessionRegistry`): a
/// connection holds one diff subscription per session.
@MainActor @Observable
public final class DiffSession {
    public enum Phase: Equatable, Sendable {
        case loading, live, reconnecting
        /// The daemon can't produce a diff for this session (not a git repository, archived, unknown): no retrying.
        case unavailable(String)
    }

    public let sessionID: SessionID
    public private(set) var summary: DiffSummary?
    public private(set) var phase: Phase = .loading
    /// Hunks fetched so far, by path; an entry is current only while its hash matches the summary's.
    public private(set) var files: [String: DiffFile] = [:]
    public private(set) var failure: String?

    @ObservationIgnored private let provider: @MainActor () -> (any DiffSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Fetches in flight, by path and hash: a newer hash is fetched even while an older one is still running.
    @ObservationIgnored private var loading: Set<String> = []
    /// The session's topic, held from the first subscribe until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold

    public init(
        session: SessionID,
        source: @escaping @MainActor () -> (any DiffSource)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil
    ) {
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
    }
}
