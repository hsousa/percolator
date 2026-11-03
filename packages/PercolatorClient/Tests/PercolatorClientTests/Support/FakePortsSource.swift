import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A scripted `PortsSource`: each `follow` takes the next queued answer (none left: a lost connection).
final class FakePortsSource: PortsSource, @unchecked Sendable {
    enum Follow {
        case stream(AsyncStream<PortsSnapshot>)
        case failure(ProtocolError)
        case networkFailure
    }

    private let lock = NSLock()
    private var follows: [Follow] = []
    private var _followCalls = 0
    private var _unsubscribes = 0

    func enqueue(_ follow: Follow) { lock.withLock { follows.append(follow) } }
    var followCalls: Int { lock.withLock { _followCalls } }
    var unsubscribes: Int { lock.withLock { _unsubscribes } }

    func follow(ports session: SessionID) async throws -> AsyncStream<PortsSnapshot> {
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

    func unsubscribe(ports session: SessionID) async throws { lock.withLock { _unsubscribes += 1 } }
}
