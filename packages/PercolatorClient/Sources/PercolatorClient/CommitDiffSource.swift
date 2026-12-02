import Foundation
import Observation
import PercolatorProtocol

/// One commit of a session's list (#1154).
public struct CommitDiffKey: Hashable, Sendable {
    public let session: SessionID
    public let sha: String

    public init(_ session: SessionID, sha: String) {
        self.session = session
        self.sha = sha
    }
}

/// One commit's own changes as a `DiffSource` (#1154): `diff.commit` once (a commit never changes), then its files' hunks
/// and blobs on demand. Holds the session's topic from `start` to `stop`, so a remote daemon answers the reads. A commit
/// the daemon doesn't list for the session (gone after a reset) is `unavailable`; a lost connection retries after the
/// backoff.
@MainActor @Observable
public final class CommitDiffSource: DiffSource {
    public let sessionID: SessionID
    public let sha: String
    public private(set) var summary: DiffSummary?
    public private(set) var phase: DiffPhase = .loading
    public private(set) var files: [String: DiffFile] = [:]
    public private(set) var failure: String?

    @ObservationIgnored private let provider: @MainActor () -> (any DiffConnection)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var blobs: DiffBlobCache

    private var target: DiffTarget { .commit(sha) }

    public init(
        session: SessionID,
        sha: String,
        source: @escaping @MainActor () -> (any DiffConnection)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil,
        blobBudget: Int = DiffSession.defaultBlobBudget
    ) {
        sessionID = session
        self.sha = sha
        provider = source
        self.backoff = backoff
        self.sleep = sleep
        hold = TopicHold(topic)
        blobs = DiffBlobCache(budget: blobBudget)
    }

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Stops a fetch still retrying and leaves the topic.
    public func stop() async {
        let running = task
        running?.cancel()
        await running?.value
        task = nil
        guard running != nil else { return }
        await hold.leave()
    }

    public func load(_ path: String) async {
        guard summary?.files.contains(where: { $0.path == path }) == true, files[path] == nil, !loading.contains(path) else { return }
        guard let source = provider() else { return }
        loading.insert(path)
        defer { loading.remove(path) }
        do {
            files[path] = try await source.diffFile(session: sessionID, path: path, target: target)
            failure = nil
        } catch is CancellationError {
            return
        } catch let error as ProtocolError where error.code == .notFound {
            return
        } catch {
            failure = (error as? ProtocolError)?.message ?? String(describing: error)
        }
    }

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
        blobs.remember(answer, hash: hash, sizeOnly: sizeOnly)
        return answer
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    summary = try await source.diffCommit(session: sessionID, sha: sha)
                    phase = .live
                    return
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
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
}
