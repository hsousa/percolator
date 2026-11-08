import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ClientSocketPathTests {
    private static func path(bytes: Int) -> String {
        let prefix = "/tmp/pc-"
        return prefix + String(repeating: "a", count: bytes - prefix.utf8.count)
    }

    @Test(.timeLimit(.minutes(1)))
    func overLongPathFailsBeforeAnyConnection() async {
        let path = Self.path(bytes: 104)
        #expect(path.utf8.count == 104)
        await #expect(throws: FramedConnectionError.socketPathTooLong(path: path, bytes: 104, limit: 103)) {
            _ = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func limitPathIsNotRejectedByTheGuard() async {
        let path = Self.path(bytes: 103)
        do {
            _ = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
            Issue.record("nothing listens there")
        } catch let error as FramedConnectionError {
            if case .socketPathTooLong = error { Issue.record("103 bytes must pass the guard") }
        } catch {}
    }

    @Test(.timeLimit(.minutes(1)))
    func limitCountsBytesNotCharacters() async {
        // 40 three-byte characters (no Unicode decomposition): 48 characters, 128 bytes.
        let path = "/tmp/pc-" + String(repeating: "世", count: 40)
        #expect(path.count < 103)
        #expect(path.utf8.count > 103)
        await #expect(throws: FramedConnectionError.socketPathTooLong(path: path, bytes: path.utf8.count, limit: 103)) {
            _ = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func socketConnectorMakesTheLengthErrorPermanent() async {
        let path = Self.path(bytes: 104)
        do {
            _ = try await SocketConnector(socket: URL(fileURLWithPath: path), clientKind: .test).connect()
            Issue.record("the guard must refuse it")
        } catch {
            #expect(error as? SocketPathTooLongError == SocketPathTooLongError(path: path, bytes: 104, limit: 103))
            #expect(error is any PermanentConnectError)
            #expect(error.localizedDescription.contains("use a shorter PERCOLATOR_HOME"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func socketConnectorKeepsOtherConnectFailuresRetryable() async {
        // Nothing listens at a path within the limit: an ordinary failure, the store retries it.
        let path = Self.path(bytes: 103)
        do {
            _ = try await SocketConnector(socket: URL(fileURLWithPath: path), clientKind: .test).connect()
            Issue.record("nothing listens there")
        } catch {
            #expect(!(error is any PermanentConnectError))
        }
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func storeBlocksOnAnOverLongSocketWithoutRetrying() async {
        let path = Self.path(bytes: 104)
        let gate = SleepGate()
        let store = DaemonStore(connector: SocketConnector(socket: URL(fileURLWithPath: path), clientKind: .test), sleep: gate.sleeper)
        store.start()
        // Either outcome ends the wait: blocked (fixed) or a retry (the bug).
        await waitUntil {
            switch store.connection {
            case .blocked, .reconnecting: true
            default: false
            }
        }
        let expected = SocketPathTooLongError(path: path, bytes: 104, limit: 103)
        #expect(store.connection == .blocked(reason: expected.description))
        #expect(store.blockingError as? SocketPathTooLongError == expected)
        #expect(!store.isRunning)
        #expect(gate.durations.isEmpty)
        await store.stop()
    }

    @Test func errorNamesTheCountLimitPathAndRemedy() {
        let text = FramedConnectionError.socketPathTooLong(path: "/x/y", bytes: 104, limit: 103).localizedDescription
        #expect(text.contains("104"))
        #expect(text.contains("103"))
        #expect(text.contains("/x/y"))
        #expect(text.contains("use a shorter PERCOLATOR_HOME"))
    }
}
