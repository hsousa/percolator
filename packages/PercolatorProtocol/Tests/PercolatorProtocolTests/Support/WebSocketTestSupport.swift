import Foundation
import Network
import Testing
@testable import PercolatorProtocol

// Shared by the WebSocket transport and listener suites.

/// Waits for a raw `NWConnection` to become ready.
func startAndWait(_ connection: NWConnection) async throws {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
        let once = ResumeOnce()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: if once.claim() { done.resume() }
            case .failed(let error), .waiting(let error): if once.claim() { done.resume(throwing: error) }
            case .cancelled: if once.claim() { done.resume(throwing: CancellationError()) }
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "test.raw-connection"))
    }
}

func sendRaw(_ connection: NWConnection, _ data: Data, opcode: NWProtocolWebSocket.Opcode) async throws {
    let context = NWConnection.ContentContext(identifier: "raw", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
            if let error { done.resume(throwing: error) } else { done.resume() }
        })
    }
}

func collect(_ transport: WebSocketTransport, count: Int) async throws -> [Frame] {
    var out: [Frame] = []
    var iterator = transport.frames.makeAsyncIterator()
    while out.count < count, let frame = try await iterator.next() { out.append(frame) }
    return out
}

/// Runs `operation` and reports whether it finished within `seconds` (a bounded wait instead of a fixed sleep).
func finishes(within seconds: Double = 10, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask { await operation(); return true }
        group.addTask { try? await Task.sleep(for: .seconds(seconds)); return false }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
}

/// Dials plain TCP (no WebSocket) and waits until connected.
func dialTCP(port: UInt16) async throws -> NWConnection {
    let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    try await startAndWait(connection)
    return connection
}

/// Completes when the peer closed (or reset) the connection.
func awaitClosed(_ connection: NWConnection) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
            if isComplete || error != nil { done.resume() }
        }
    }
}

/// Drains `transport.frames` and returns the error it ended with (nil for a clean end).
func finalError(of transport: some FrameTransport) async -> (any Error)? {
    do {
        for try await _ in transport.frames {}
        return nil
    } catch {
        return error
    }
}

/// Polls `condition` (bounded) until it holds.
func eventually(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
    }
    return condition()
}
