import Foundation
import PercolatorClient
import PercolatorProtocol

/// Fakes for host scopes over a `HostsStore` (no daemon, no Keychain, no real `hosts.json`).
@MainActor enum HostFixtures {
    struct NeverConnects: DaemonConnecting {
        func connect() async throws -> any DaemonLink { throw ClientError.connectionClosed }
    }

    /// A link that answers every request with `.accepted` and never drops (a daemon that is just there).
    final class StaticLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation

        init(host: String) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test-\(host)", hostID: HostID(rawValue: host),
                snapshot: Snapshot(projects: [], sessions: []), seq: 0
            )
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    struct Connects: DaemonConnecting {
        let host: String
        func connect() async throws -> any DaemonLink { StaticLink(host: host) }
    }

    static func directory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-hostscope-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    static func url(_ name: String) -> URL { URL(string: "wss://\(name).example.com/percolator")! }

    /// A store whose remote hosts never connect and whose registry lives in a temp file.
    static func hosts(local: any DaemonConnecting = NeverConnects()) -> HostsStore {
        let registry = HostRegistry(file: directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        return HostsStore(
            local: local, onLocalVersionMismatch: nil, registry: registry,
            backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))
        ) { _, _ in NeverConnects() }
    }

    /// Polls `condition` on the main actor until it holds, `timeout` passes (none by default: the test's `.timeLimit`
    /// bounds a wait for a state, #452; a timeout is for asserting that something does NOT happen) or the test is cancelled.
    static func eventually(timeout: Duration? = nil, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = timeout.map { ContinuousClock.now + $0 }
        while deadline.map({ ContinuousClock.now < $0 }) ?? true {
            if condition() { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        return condition()
    }
}
