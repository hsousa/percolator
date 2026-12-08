import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A `SlotSource` the test drives. Each `followSlots` takes the next queued answer.
final class FakeSlotSource: SlotSource, @unchecked Sendable {
    enum Answer {
        case stream(SlotSnapshot, AsyncStream<SlotSnapshot>)
        case failure(ProtocolError)
        case networkFailure
    }

    private let lock = NSLock()
    private var answers: [Answer] = []
    private var _followCalls = 0
    private var _unfollows = 0
    private var _prioritized: [SessionID] = []
    private var _cancelled: [String] = []
    private var _shutDown: [String] = []
    private var _kept: [String] = []
    var simulatorError: (any Error)?
    var shutDown: [String] { lock.withLock { _shutDown } }
    var kept: [String] { lock.withLock { _kept } }
    var prioritizeError: (any Error)?
    var cancelError: (any Error)?

    func enqueue(_ answer: Answer) { lock.withLock { answers.append(answer) } }
    var followCalls: Int { lock.withLock { _followCalls } }
    var unfollows: Int { lock.withLock { _unfollows } }
    var prioritized: [SessionID] { lock.withLock { _prioritized } }
    var cancelled: [String] { lock.withLock { _cancelled } }

    func followSlots() async throws -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) {
        let answer: Answer? = lock.withLock {
            _followCalls += 1
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        switch answer {
        case .stream(let snapshot, let events)?: return (snapshot, events)
        case .failure(let error)?: throw error
        case .networkFailure?, nil: throw ClientError.connectionClosed
        }
    }

    func unfollowSlots() async throws { lock.withLock { _unfollows += 1 } }

    func prioritizeSlot(session: SessionID, minutes: Int?) async throws {
        if let prioritizeError { throw prioritizeError }
        lock.withLock { _prioritized.append(session) }
    }

    func cancelSlot(job: String) async throws {
        if let cancelError { throw cancelError }
        lock.withLock { _cancelled.append(job) }
    }

    func shutdownSlotSimulator(udid: String) async throws {
        if let simulatorError { throw simulatorError }
        lock.withLock { _shutDown.append(udid) }
    }

    func keepSlotSimulator(udid: String, minutes: Int?) async throws {
        if let simulatorError { throw simulatorError }
        lock.withLock { _kept.append("\(udid) \(minutes.map(String.init) ?? "default")") }
    }
}
