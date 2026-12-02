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
    private var _followScopes: [DiffScope] = []
    private var _unsubscribeScopes: [DiffScope] = []
    private var _fileTargets: [DiffTarget] = []
    private var _blobTargets: [DiffTarget] = []
    private var _commitCalls: [String] = []
    /// `diffCommit` answers in order; none left is a lost connection.
    private var commitAnswers: [Result<DiffSummary, any Error>] = []
    private var heldFirstFile = false
    private var releaseFirstFile: CheckedContinuation<Void, Never>?
    var fileResults: [String: DiffFile] = [:]
    /// When set, every `diffFile` fails with it.
    var fileError: (any Error)?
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
    var followScopes: [DiffScope] { lock.withLock { _followScopes } }
    var unsubscribeScopes: [DiffScope] { lock.withLock { _unsubscribeScopes } }
    var fileTargets: [DiffTarget] { lock.withLock { _fileTargets } }
    var blobTargets: [DiffTarget] { lock.withLock { _blobTargets } }
    var commitCalls: [String] { lock.withLock { _commitCalls } }
    func enqueueCommit(_ answer: Result<DiffSummary, any Error>) { lock.withLock { commitAnswers.append(answer) } }

    func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        let answer: Answer? = lock.withLock {
            _followCalls += 1
            _followScopes.append(scope)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        switch answer {
        case .stream(let summary, let events)?: return (summary, events)
        case .failure(let error)?: throw error
        case .networkFailure?, nil: throw ClientError.connectionClosed
        }
    }

    func diffFile(session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
        let hold: Bool = lock.withLock {
            _fileCalls.append(path)
            _fileTargets.append(target)
            defer { heldFirstFile = false }
            return heldFirstFile
        }
        let (result, error) = lock.withLock { (fileResults[path], fileError) }
        if hold { await withCheckedContinuation { c in lock.withLock { releaseFirstFile = c } } }
        if let error { throw error }
        guard let file = result else { throw ProtocolError(code: .notFound, message: "No changes in \(path)") }
        return file
    }

    func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
        let key = "\(side.rawValue):\(path)"
        let result: DiffBlob? = lock.withLock {
            _blobCalls.append(sizeOnly ? key + "#size" : key)
            _blobTargets.append(target)
            return blobResults[key]
        }
        guard let result else { throw ProtocolError(code: .notFound, message: "No such side") }
        return sizeOnly ? DiffBlob(sessionID: session, path: path, side: side, size: result.size, data: nil) : result
    }

    func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary {
        let answer: Result<DiffSummary, any Error>? = lock.withLock {
            _commitCalls.append(sha)
            return commitAnswers.isEmpty ? nil : commitAnswers.removeFirst()
        }
        guard let answer else { throw ClientError.connectionClosed }
        return try answer.get()
    }

    func unsubscribe(diff: SessionID, scope: DiffScope) async throws {
        lock.withLock {
            _unsubscribes += 1
            _unsubscribeScopes.append(scope)
        }
    }
}
