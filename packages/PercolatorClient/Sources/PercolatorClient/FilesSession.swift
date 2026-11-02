import Foundation
import Observation
import PercolatorProtocol

/// One session's workspace as the client knows it (#226): follows `files.subscribe`, keeps the folders loaded so far and
/// re-lists only those a `files.changed` names (all of them after a (re)subscribe or an overflow). Shared per session
/// (`FilesSessionRegistry`): a connection holds one files subscription per session. Expansion, selection and preview are
/// each window's (`FileTreeModel`). Never touches the filesystem: every listing is the daemon's.
@MainActor @Observable
public final class FilesSession {
    public enum Phase: Equatable, Sendable {
        case loading, live, reconnecting
        /// The daemon won't show this session's files (archived, unknown): no retrying.
        case unavailable(String)
    }

    public enum Listing: Equatable, Sendable {
        case loaded([FileEntry])
        /// The folder's first listing failed (`load` tries again).
        case failed(code: ProtocolError.Code?, message: String)
    }

    public struct Failure: Equatable, Sendable {
        public var code: ProtocolError.Code?
        public var message: String

        public init(code: ProtocolError.Code?, message: String) {
            self.code = code
            self.message = message
        }
    }

    /// What one load or re-list changed: folders listed again (or newly failed), and loaded folders that are gone (each
    /// dropped with its loaded descendants, which are not listed separately).
    public struct Change: Equatable, Sendable {
        public var relisted: Set<String>
        public var vanished: Set<String>

        public init(relisted: Set<String>, vanished: Set<String>) {
            self.relisted = relisted
            self.vanished = vanished
        }
    }

    public let sessionID: SessionID
    public private(set) var phase: Phase = .loading
    /// By workspace-relative folder (`""` = the root).
    public private(set) var listings: [String: Listing] = [:]
    /// Loaded folders whose newest re-list failed (anything but `notFound`): `listings` keeps the last good one. Cleared by
    /// the next listing that succeeds.
    public private(set) var refreshFailures: [String: Failure] = [:]
    /// Loaded folders the daemon listed only the first `FileListing.maxEntries` entries of (its newest listing said so).
    public private(set) var truncated: Set<String> = []

    /// Folders with a first listing in flight (a second `load` of one returns at once).
    @ObservationIgnored private var loading: Set<String> = []
    /// Folders asked for while there was no connection (or it dropped mid-listing): the next (re)subscribe lists them.
    @ObservationIgnored private var pending: Set<String> = []
    /// The newest listing request per folder: an answer is applied only while its request is still the newest, so a
    /// listing that started before a change (or before `stop`, or the folder vanishing) never overwrites a newer one.
    @ObservationIgnored private var generations: [String: UInt64] = [:]
    @ObservationIgnored private var nextGeneration: UInt64 = 0

    @ObservationIgnored private let provider: @MainActor () -> (any FilesSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var observers: [UUID: @MainActor (Change) -> Void] = [:]
    /// The session's topic, held from the first subscribe until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold

    public init(
        session: SessionID, source: @escaping @MainActor () -> (any FilesSource)?, backoff: Backoff = .standard,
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

    /// The session may show again (unarchived): a follow the daemon refused (`.unavailable`) is tried once more, from
    /// `.loading`, re-listing the root as a first follow does. No-op unless unavailable and started (a stopped session
    /// starts again only through `start`).
    public func retryIfUnavailable() {
        guard case .unavailable = phase, let finished = task else { return }
        task = nil
        phase = .loading
        start(after: finished)
    }

    /// Stops following and unsubscribes, so the daemon releases the watch when nobody else follows. Listings still in
    /// flight are dropped when they answer.
    public func stop() async {
        let running = task
        running?.cancel()
        await running?.value
        task = nil
        forget()
        guard running != nil else { return }
        if let source = provider() { try? await source.unsubscribe(files: sessionID) }
        await hold.leave()
    }

    /// Lists `dir` unless it is loaded (with no failed re-list) or loading; a failed listing is tried again. A folder
    /// that is gone (`notFound`) is reported vanished, never stored.
    public func load(_ dir: String) async {
        if case .loaded = listings[dir], refreshFailures[dir] == nil { return }
        guard !loading.contains(dir) else { return }
        guard let source = provider() else {
            pending.insert(dir)
            return
        }
        loading.insert(dir)
        defer { loading.remove(dir) }
        let generation = begin(dir)
        let result: Result<FileListing, any Error>
        do {
            result = .success(try await source.listFiles(session: sessionID, path: dir))
        } catch is CancellationError {
            // The caller went away, not the folder's need: others may have deduped against this load (a second `load`
            // returns at once), so it is listed again on its own, or by the next (re)subscribe while not following.
            guard generations[dir] == generation else { return }
            generations[dir] = nil
            pending.insert(dir)
            if task != nil { Task { [weak self] in await self?.load(dir) } }
            return
        } catch {
            result = .failure(error)
        }
        guard generations[dir] == generation else { return }
        generations[dir] = nil
        if case .failure(let error) = result, Self.isDisconnect(error) {
            pending.insert(dir)
            return
        }
        var change = Change(relisted: [], vanished: [])
        apply(result, to: dir, into: &change)
        if change != Change(relisted: [], vanished: []) { notify(change) }
    }

    public func read(_ path: String) async throws -> FileContent {
        guard let source = provider() else { throw ClientError.connectionClosed }
        return try await source.readFile(session: sessionID, path: path)
    }

    public func search(_ query: String) async throws -> FileSearchResult {
        guard let source = provider() else { throw ClientError.connectionClosed }
        return try await source.searchFiles(session: sessionID, query: query)
    }

    /// `handler` runs after every load and re-list that changed something. Balance with `unobserve`.
    public func observe(_ handler: @escaping @MainActor (Change) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    public func unobserve(_ token: UUID) { observers[token] = nil }

    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    public static func name(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    // MARK: Following

    /// Accepted streams in a row that may end with no batch and still reset the backoff; past this each one waits longer.
    static let maxQuietResubscribes = 3

    private func run() async {
        var attempt = 0
        var quietEnds = 0
        while !Task.isCancelled {
            // Remote daemons admit the stream only once the session's topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let events = try await source.follow(files: sessionID)
                    // A stream accepted then ended at once, again and again, must not resubscribe at the first delay forever.
                    if quietEnds < Self.maxQuietResubscribes { attempt = 0 }
                    phase = .live
                    // Whatever changed while not following: every known folder again (the root, the first time).
                    await relist(known.union([""]), using: source)
                    var delivered = false
                    // A batch arriving while one is re-listed waits in the stream's buffer (16 newest, then overflow).
                    for await change in events {
                        if !delivered {
                            // A stream that carries batches is healthy: the next drop starts the backoff over.
                            delivered = true
                            quietEnds = 0
                            attempt = 0
                        }
                        let dirs = change.overflow == true ? known : Set(change.dirs).intersection(known)
                        await relist(dirs, using: source)
                    }
                    if !delivered { quietEnds += 1 }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    // The connection lost (or never got) the topic: join again, then retry after the backoff.
                    await hold.rejoin()
                } catch let error as ProtocolError where [.notFound, .invalidRequest].contains(error.code) {
                    // Nothing to show beside the reason: no stale tree.
                    forget()
                    phase = .unavailable(error.message)
                    return
                } catch {
                    // Fall through to the backoff below.
                }
            }
            // A stream that ended (lost connection, or ended by the daemon) waits too: the next follow says which.
            if Task.isCancelled { return }
            phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    /// Folders loaded, loading or waiting for a connection: what a change can make stale.
    private var known: Set<String> { Set(listings.keys).union(loading).union(pending) }

    private func forget() {
        listings = [:]
        refreshFailures = [:]
        truncated = []
        generations = [:]
        pending = []
    }

    /// Parents before children, so a folder found gone in its parent's new listing isn't listed itself.
    private func relist(_ dirs: Set<String>, using source: any FilesSource) async {
        var change = Change(relisted: [], vanished: [])
        for dir in dirs.sorted(by: { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }) {
            if Task.isCancelled { return }
            guard !change.vanished.contains(where: { Self.isSelfOrDescendant(dir, of: $0) }) else { continue }
            let generation = begin(dir)
            let result: Result<FileListing, any Error>
            do {
                result = .success(try await source.listFiles(session: sessionID, path: dir))
            } catch is CancellationError {
                return
            } catch {
                result = .failure(error)
            }
            guard generations[dir] == generation else { continue }
            generations[dir] = nil
            if case .failure(let error) = result, Self.isDisconnect(error) {
                // Not the folder's failure: the connection is gone, and the resubscribe re-lists everything known.
                if listings[dir] == nil { pending.insert(dir) }
                break
            }
            apply(result, to: dir, into: &change)
        }
        if change != Change(relisted: [], vanished: []) { notify(change) }
    }

    /// Stores one listing answer. A loaded folder whose listing fails (anything but `notFound`) keeps its old entries.
    private func apply(_ result: Result<FileListing, any Error>, to dir: String, into change: inout Change) {
        pending.remove(dir)
        switch result {
        case .success(let listing):
            let entries = listing.entries
            listings[dir] = .loaded(entries)
            if listing.truncated == true { truncated.insert(dir) } else { truncated.remove(dir) }
            refreshFailures[dir] = nil
            change.relisted.insert(dir)
            let folders = Set(entries.filter { $0.kind == .dir }.map(\.name))
            let children = known.filter { $0 != dir && !$0.isEmpty && Self.parent(of: $0) == dir && !folders.contains(Self.name(of: $0)) }
            for child in children { vanish(child, into: &change) }
        case .failure(let error as ProtocolError) where error.code == .notFound && !dir.isEmpty:
            vanish(dir, into: &change)
        case .failure(let error):
            let failure = Failure(code: (error as? ProtocolError)?.code, message: Self.message(error))
            if case .loaded = listings[dir] {
                refreshFailures[dir] = failure
            } else {
                listings[dir] = .failed(code: failure.code, message: failure.message)
            }
            change.relisted.insert(dir)
        }
    }

    /// Drops `dir` with every loaded descendant; listings of them still in flight are dropped when they answer.
    private func vanish(_ dir: String, into change: inout Change) {
        change.vanished.insert(dir)
        change.relisted = change.relisted.filter { !Self.isSelfOrDescendant($0, of: dir) }
        listings = listings.filter { !Self.isSelfOrDescendant($0.key, of: dir) }
        refreshFailures = refreshFailures.filter { !Self.isSelfOrDescendant($0.key, of: dir) }
        truncated = truncated.filter { !Self.isSelfOrDescendant($0, of: dir) }
        generations = generations.filter { !Self.isSelfOrDescendant($0.key, of: dir) }
        pending = pending.filter { !Self.isSelfOrDescendant($0, of: dir) }
    }

    private func begin(_ dir: String) -> UInt64 {
        nextGeneration &+= 1
        generations[dir] = nextGeneration
        return nextGeneration
    }

    private func notify(_ change: Change) {
        for handler in observers.values { handler(change) }
    }

    private static func isSelfOrDescendant(_ path: String, of dir: String) -> Bool {
        path == dir || path.hasPrefix(dir + "/")
    }

    /// The connection closed under the request: no answer about the folder.
    private static func isDisconnect(_ error: any Error) -> Bool {
        guard let error = error as? ClientError else { return false }
        return error == .connectionClosed || error == .eventBufferOverflow
    }

    private static func message(_ error: any Error) -> String {
        (error as? ProtocolError)?.message ?? String(describing: error)
    }
}
