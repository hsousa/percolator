import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A `DiffConnection` the test drives. Each `follow` takes the next queued answer; files come from `fileResults`.
final class FakeDiffConnection: DiffConnection, @unchecked Sendable {
    enum Answer {
        case stream(DiffSummary, AsyncStream<DiffSummary>)
        case failure(ProtocolError)
        case networkFailure
    }

    private let lock = NSLock()
    private var answers: [Answer] = []
    private var _followCalls = 0
    private var _fileCalls: [String] = []
    private var _unsubscribes = 0
    private var heldFirstFile = false
    private var releaseFirstFile: CheckedContinuation<Void, Never>?
    var fileResults: [String: DiffFile] = [:]
    /// `diffBlob` answers by "<side>:<path>"; a missing key is `notFound`.
    var blobResults: [String: DiffBlob] = [:]
    private var _blobCalls: [String] = []
    var blobCalls: [String] { lock.withLock { _blobCalls } }

    /// The next `diffFile` answers only after `releaseHeldFile()`, with what `fileResults` held when it was called.
    func holdFirstFile() { lock.withLock { heldFirstFile = true } }
    func releaseHeldFile() { lock.withLock { let c = releaseFirstFile; releaseFirstFile = nil; return c }?.resume() }

    func enqueue(_ answer: Answer) { lock.withLock { answers.append(answer) } }
    var followCalls: Int { lock.withLock { _followCalls } }
    var fileCalls: [String] { lock.withLock { _fileCalls } }
    var unsubscribes: Int { lock.withLock { _unsubscribes } }

    func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        let answer: Answer? = lock.withLock {
            _followCalls += 1
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        switch answer {
        case .stream(let summary, let events)?: return (summary, events)
        case .failure(let error)?: throw error
        case .networkFailure?, nil: throw ClientError.connectionClosed
        }
    }

    func diffFile(session: SessionID, path: String) async throws -> DiffFile {
        let hold: Bool = lock.withLock {
            _fileCalls.append(path)
            defer { heldFirstFile = false }
            return heldFirstFile
        }
        let result = lock.withLock { fileResults[path] }
        if hold { await withCheckedContinuation { c in lock.withLock { releaseFirstFile = c } } }
        guard let file = result else { throw ProtocolError(code: .notFound, message: "No changes in \(path)") }
        return file
    }

    func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob {
        let key = "\(side.rawValue):\(path)"
        let result: DiffBlob? = lock.withLock {
            _blobCalls.append(sizeOnly ? key + "#size" : key)
            return blobResults[key]
        }
        guard let result else { throw ProtocolError(code: .notFound, message: "No such side") }
        return sizeOnly ? DiffBlob(sessionID: session, path: path, side: side, size: result.size, data: nil) : result
    }

    func unsubscribe(diff: SessionID) async throws { lock.withLock { _unsubscribes += 1 } }
}
