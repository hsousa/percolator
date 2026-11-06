import Foundation
import PercolatorProtocol

extension DaemonServer {
    /// `simulator.subscribe`/`simulator.unsubscribe` from the read loop (#290), before its `simulator.` gate. Subscribe: a
    /// remote connection needs `sub session:<id>` (else `notSubscribed`), no state source → `simulatorUnavailable`; a second
    /// subscribe replaces the first (`followSimulators`). Unsubscribe: answered once the stream is done, so no push follows.
    static func followSimulatorRequest(
        _ request: Request, id: UInt64, served: Served, topics: Set<SessionID>, streams: inout [SessionID: Task<Void, Never>],
        on connection: any FrameTransport
    ) async throws {
        switch request {
        case .simulatorSubscribe(let target):
            if served.kind.isRemote, !topics.contains(target.sessionID) {
                try await send(.failure(notSubscribed(target.sessionID)), id: id, on: connection)
                return
            }
            guard let states = served.simulatorStates else {
                try await send(.failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")), id: id, on: connection)
                return
            }
            let previous = streams[target.sessionID]
            previous?.cancel()
            streams[target.sessionID] = Task {
                await followSimulators(target.sessionID, requestID: id, replacing: previous, states: states, on: connection)
            }
        case .simulatorUnsubscribe(let target):
            let previous = streams[target.sessionID]
            previous?.cancel()
            streams[target.sessionID] = Task {
                await previous?.value
                _ = try? await send(.accepted, id: id, on: connection)
            }
        default:
            // Unreachable: the read loop calls this only for subscribe/unsubscribe; answered anyway so a request is never dropped.
            try await send(.failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a simulator stream request")), id: id, on: connection)
        }
    }

    /// One `simulator.subscribe` (#290), the `followPorts` way: waits for the stream (or unsubscribe) it replaces,
    /// subscribes, answers `.accepted`, pushes the session's current state as a `simulator` envelope, then every change until
    /// cancelled or the hub ends the stream. Cancelled before it answers, it answers with a failure. However it ends, it
    /// gives the subscription back (`unsubscribe(id)`), so the last one leaving stops the polling. Only a failed send drops
    /// the connection.
    static func followSimulators(
        _ session: SessionID, requestID: UInt64, replacing previous: Task<Void, Never>?, states: any SimulatorStateSubscribing,
        on connection: any FrameTransport
    ) async {
        // The replaced stream must be fully done before the answer goes out, or one of its pushes could land after it.
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This simulator subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let subscription = await states.subscribe(session)
        guard !Task.isCancelled else {
            await states.unsubscribe(subscription.id)
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            if try await send(.accepted, id: requestID, on: connection) {
                try await connection.send(Envelope.simulator(subscription.state).frame())
                for await state in subscription.events {
                    try await connection.send(Envelope.simulator(state).frame())
                }
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
        await states.unsubscribe(subscription.id)
    }
}
