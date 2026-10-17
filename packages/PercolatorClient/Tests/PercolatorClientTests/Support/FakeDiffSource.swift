import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A `DiffSource` the test drives. Each `follow` takes the next queued answer; files come from `fileResults`.
final class FakeDiffSource: DiffSource, @unchecked Sendable {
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
    var fileResults: [String: DiffFile] = [:]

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
        lock.withLock { _fileCalls.append(path) }
        guard let file = fileResults[path] else { throw ProtocolError(code: .notFound, message: "No changes in \(path)") }
        return file
    }

    func unsubscribe(diff: SessionID) async throws { lock.withLock { _unsubscribes += 1 } }
}
