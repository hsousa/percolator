import Foundation
import PercolatorProtocol
import Synchronization

/// Closes a connection when an armed deadline passes. Arming again replaces the running deadline; `disarm` stops it;
/// `close` stops it for good (later arms are ignored), so a task racing the connection's end can't leave one running.
final class ConnectionDeadline: Sendable {
    private let clock: any Clock<Duration>
    private let connection: any FrameTransport
    private let state = Mutex<(task: Task<Void, Never>?, closed: Bool)>((nil, false))

    init(clock: any Clock<Duration>, connection: any FrameTransport) {
        self.clock = clock
        self.connection = connection
    }

    func arm(_ duration: Duration) {
        let replaced = state.withLock { state -> Task<Void, Never>? in
            guard !state.closed else { return nil }
            defer {
                state.task = Task { [clock, connection] in
                    do { try await clock.sleep(for: duration) } catch { return }
                    connection.cancel()
                }
            }
            return state.task
        }
        replaced?.cancel()
    }

    func disarm() {
        state.withLock { state in
            defer { state.task = nil }
            return state.task
        }?.cancel()
    }

    func close() {
        state.withLock { state in
            state.closed = true
            defer { state.task = nil }
            return state.task
        }?.cancel()
    }
}
