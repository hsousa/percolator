import Foundation
import Network
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The real dial seam against real loopback sockets: a refusal is final (not retried until the timeout), and a
/// connected socket moves bytes both ways and reports the target's orderly close as nil.
@Suite(.timeLimit(.minutes(1))) struct NetworkPortDialerTests {
    @Test func aPortNobodyListensOnIsRefusedNotTimedOut() async throws {
        let port = try await freePort()
        let started = ContinuousClock.now
        await #expect(throws: PortDialError.refused) {
            _ = try await NetworkPortDialer().dial(port: port, address: .ipv4, timeout: .seconds(20))
        }
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func aConnectedSocketMovesBytesBothWaysAndSeesEOF() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let queue = DispatchQueue(label: "test.port-target")
        // The target: echoes what it reads once, then closes in order.
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, _ in
                // `.finalMessage` sends the FIN (an orderly close); the default context would leave the stream open.
                connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { (ready: CheckedContinuation<UInt16, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error), .waiting(let error):
                    if once.claim() { ready.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        let socket = try await NetworkPortDialer().dial(port: port, address: .ipv4, timeout: .seconds(3))
        defer { socket.cancel() }
        try await socket.send(Data("ping".utf8))
        var echoed = Data()
        while let chunk = try await socket.receive(maxLength: 1024) { echoed.append(chunk) }
        #expect(echoed == Data("ping".utf8))
    }
}
