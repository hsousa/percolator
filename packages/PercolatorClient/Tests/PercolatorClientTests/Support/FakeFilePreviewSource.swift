import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A scripted `FilePreviewSource`. Each `follow` takes the next queued answer (none left: a lost connection); each
/// `readFile` the next queued read (none left: the last one again); `readFileRange` asks `range`.
final class FakeFilePreviewSource: FilePreviewSource, @unchecked Sendable {
    enum Follow {
        case stream(AsyncStream<FileChange>)
        case failure(ProtocolError)
        case networkFailure
    }

    enum Read {
        case content(FileContent)
        case refused(ProtocolError)
        case lost
        /// Suspends until the reading task is cancelled (a hung request), then throws `CancellationError`.
        case hang
    }

    private let lock = NSLock()
    private var follows: [Follow] = []
    private var reads: [Read] = []
    private var lastRead: Read?
    private var _followCalls = 0
    private var _readCalls = 0
    private var _rangeCalls: [Int] = []
    private var _unwatches = 0
    private var _range: @Sendable (Int, Int) throws -> FileChunk = { _, _ in throw ClientError.connectionClosed }

    func enqueue(_ follow: Follow) { lock.withLock { follows.append(follow) } }
    func enqueue(_ read: Read) { lock.withLock { reads.append(read) } }
    func setRange(_ range: @escaping @Sendable (_ offset: Int, _ length: Int) throws -> FileChunk) { lock.withLock { _range = range } }
    var followCalls: Int { lock.withLock { _followCalls } }
    var readCalls: Int { lock.withLock { _readCalls } }
    /// The offsets asked, in order.
    var rangeCalls: [Int] { lock.withLock { _rangeCalls } }
    var unwatches: Int { lock.withLock { _unwatches } }

    func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange> {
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

    func unwatch(file path: String, in session: SessionID) async throws { lock.withLock { _unwatches += 1 } }

    func readFile(session: SessionID, path: String) async throws -> FileContent {
        let next: Read? = lock.withLock {
            _readCalls += 1
            if !reads.isEmpty { lastRead = reads.removeFirst() }
            return lastRead
        }
        switch next {
        case .content(let content)?: return content
        case .refused(let error)?: throw error
        case .lost?, nil: throw ClientError.connectionClosed
        case .hang?:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
    }

    func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
        let range = lock.withLock {
            _rangeCalls.append(offset)
            return _range
        }
        return try range(offset, length)
    }
}
