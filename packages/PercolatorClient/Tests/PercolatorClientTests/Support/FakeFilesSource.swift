import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A scripted `FilesSource`: `tree` answers `listFiles` (a missing folder is `notFound`), `contents` answers `readFile`,
/// `searchResult` (or a query's own) answers `searchFiles`; `delayRead`/`delaySearch` make one path or query answer
/// late (with what was set when it was called); each `follow` takes the next queued answer (none left: a lost connection).
final class FakeFilesSource: FilesSource, @unchecked Sendable {
    enum Follow {
        case stream(AsyncStream<FilesChanged>)
        case failure(ProtocolError)
        case networkFailure
    }

    private let lock = NSLock()
    private var follows: [Follow] = []
    private var _followCalls = 0
    private var _tree: [String: [FileEntry]] = [:]
    /// Folders whose listing says `truncated`.
    private var _truncated: Set<String> = []
    private var _listCalls: [String] = []
    private var _readCalls: [String] = []
    private var _searchCalls: [String] = []
    private var _unsubscribes = 0
    private var _contents: [String: FileContent] = [:]
    private var _searchResult = FileSearchResult(paths: [], truncated: false)
    private var _listFailures: [String: any Error] = [:]
    private var _readFailures: [String: any Error] = [:]
    private var readDelays: [String: Duration] = [:]
    private var searchResults: [String: FileSearchResult] = [:]
    private var searchDelays: [String: Duration] = [:]
    private var searchFailure: (any Error)?
    /// Folders whose next listing waits for `releaseList`, answering with what `tree` held when it was called.
    private var heldLists: Set<String> = []
    private var listWaiters: [String: CheckedContinuation<Void, Never>] = [:]

    func enqueue(_ follow: Follow) { lock.withLock { follows.append(follow) } }
    func failRead(_ path: String, with error: (any Error)?) { lock.withLock { _readFailures[path] = error } }
    func setTree(_ tree: [String: [FileEntry]], truncated: Set<String> = []) { lock.withLock { (_tree, _truncated) = (tree, truncated) } }
    func setContent(_ content: FileContent?, for path: String) { lock.withLock { _contents[path] = content } }
    func setSearchResult(_ result: FileSearchResult) { lock.withLock { _searchResult = result } }
    func delayRead(_ path: String, by delay: Duration) { lock.withLock { readDelays[path] = delay } }
    func setSearchResult(_ result: FileSearchResult, for query: String) { lock.withLock { searchResults[query] = result } }
    func delaySearch(_ query: String, by delay: Duration) { lock.withLock { searchDelays[query] = delay } }
    func failSearch(with error: (any Error)?) { lock.withLock { searchFailure = error } }
    func failList(_ dir: String, with error: (any Error)?) { lock.withLock { _listFailures[dir] = error } }
    func holdList(_ dir: String) { lock.withLock { _ = heldLists.insert(dir) } }
    var isListHeld: Bool { lock.withLock { !listWaiters.isEmpty } }
    func releaseList(_ dir: String) { lock.withLock { listWaiters.removeValue(forKey: dir) }?.resume() }
    var followCalls: Int { lock.withLock { _followCalls } }
    var listCalls: [String] { lock.withLock { _listCalls } }
    var readCalls: [String] { lock.withLock { _readCalls } }
    var searchCalls: [String] { lock.withLock { _searchCalls } }
    var unsubscribes: Int { lock.withLock { _unsubscribes } }

    func follow(files: SessionID) async throws -> AsyncStream<FilesChanged> {
        let next: Follow? = lock.withLock {
            _followCalls += 1
            return follows.isEmpty ? nil : follows.removeFirst()
        }
        switch next {
        case .stream(let events)?: return events
        case .failure(let error)?: throw error
        case .networkFailure?, nil: throw ClientError.connectionClosed
        }
    }

    func unsubscribe(files: SessionID) async throws { lock.withLock { _unsubscribes += 1 } }

    func listFiles(session: SessionID, path: String) async throws -> FileListing {
        let (entries, truncated, failure, hold): ([FileEntry]?, Bool, (any Error)?, Bool) = lock.withLock {
            _listCalls.append(path)
            return (_tree[path], _truncated.contains(path), _listFailures[path], heldLists.remove(path) != nil)
        }
        if hold {
            await withCheckedContinuation { waiter in lock.withLock { listWaiters[path] = waiter } }
            // A caller cancelled while held answers as a cancelled request would.
            if Task.isCancelled { throw CancellationError() }
        }
        if let failure { throw failure }
        guard let entries else { throw ProtocolError(code: .notFound, message: "No such folder: \(path)") }
        return FileListing(entries: entries, truncated: truncated ? true : nil)
    }

    func readFile(session: SessionID, path: String) async throws -> FileContent {
        let (content, failure, delay): (FileContent?, (any Error)?, Duration?) = lock.withLock {
            _readCalls.append(path)
            return (_contents[path], _readFailures[path], readDelays[path])
        }
        if let delay { try? await Task.sleep(for: delay) }
        if let failure { throw failure }
        guard let content else { throw ProtocolError(code: .notFound, message: "No such file: \(path)") }
        return content
    }

    func searchFiles(session: SessionID, query: String) async throws -> FileSearchResult {
        let (result, failure, delay): (FileSearchResult, (any Error)?, Duration?) = lock.withLock {
            _searchCalls.append(query)
            return (searchResults[query] ?? _searchResult, searchFailure, searchDelays[query])
        }
        if let delay { try? await Task.sleep(for: delay) }
        if let failure { throw failure }
        return result
    }
}

/// Records the delays a `FilesSession` waits (its `sleep`), waiting only 5 ms each.
final class DelayLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _delays: [Duration] = []
    var delays: [Duration] { lock.withLock { _delays } }

    func sleep(_ delay: Duration) async throws {
        lock.withLock { _delays.append(delay) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Collects what a main-actor callback reports (a closure can't mutate a captured `var` under strict concurrency).
@MainActor
final class Log<Item> {
    var items: [Item] = []
    func record(_ item: Item) { items.append(item) }
}
