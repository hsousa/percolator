import Foundation
import PercolatorProtocol

public enum ClientError: Error, Equatable, Sendable {
    case connectionClosed
    case unexpectedResponse
    case eventBufferOverflow
}

/// Connection to `percolatord`: correlated request/response plus a stream of pushed events.
public actor DaemonClient {
    private let connection: FramedConnection
    private var nextID: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<Response, any Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var closed = false
    private let eventsContinuation: AsyncStream<SequencedEvent>.Continuation
    /// One conversation subscription. Until the subscribe response is known, events are held: the server sends the
    /// snapshot before any event of the new subscription, so whatever arrives first is a replaced subscription's
    /// stale tail or is only meaningful relative to the snapshot's seq.
    private struct AgentSubscription {
        let continuation: AsyncStream<AgentStreamEvent>.Continuation
        let capacity: Int
        var watermark: UInt64?
        var held: [AgentStreamEvent] = []
    }
    private var agentStreams: [AgentID: AgentSubscription] = [:]
    public nonisolated let events: AsyncStream<SequencedEvent>

    /// Events that may queue unread before the client gives up and closes.
    public static let defaultEventCapacity = 4096

    init(connection: FramedConnection, eventCapacity: Int = DaemonClient.defaultEventCapacity) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        self.connection = connection
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self, bufferingPolicy: .bufferingOldest(eventCapacity))
        self.events = stream
        self.eventsContinuation = continuation
    }

    public static func connect(socketPath: URL, clientKind: ClientKind, eventCapacity: Int = defaultEventCapacity) async throws -> (client: DaemonClient, welcome: Welcome) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        let connection = try await FramedConnection.connect(unixPath: socketPath.path)
        let client = DaemonClient(connection: connection, eventCapacity: eventCapacity)
        await client.startReading()
        do {
            let response = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: clientKind)))
            switch response {
            case .welcome(let welcome):
                return (client, welcome)
            case .failure(let error):
                throw error
            default:
                throw ClientError.unexpectedResponse
            }
        } catch {
            await client.close()
            throw error
        }
    }

    public func request(_ request: Request) async throws -> Response {
        if closed { throw ClientError.connectionClosed }
        let id = nextID
        nextID += 1
        let frame = try Envelope.request(id: id, request).frame()
        let connection = self.connection
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if closed {
                    continuation.resume(throwing: ClientError.connectionClosed)
                    return
                }
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                // Register before sending so a fast response can never miss its continuation.
                pending[id] = continuation
                Task.detached { [weak self] in
                    do {
                        try await connection.send(frame)
                    } catch {
                        await self?.fail(id, with: error)
                    }
                }
            }
        } onCancel: {
            // Whichever of response/cancel removes the id from `pending` first resumes it.
            Task { await self.fail(id, with: CancellationError()) }
        }
    }

    /// Starts following `agent`'s conversation: its current state, then every later event in order.
    /// The stream ends on `unsubscribe`, when the connection closes, or when the consumer falls more than
    /// `capacity` events behind (resubscribe to resync). Subscribing again replaces the previous stream.
    public func subscribe(agent: AgentID, capacity: Int = DaemonClient.defaultEventCapacity) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        precondition(capacity > 0, "capacity must be positive")
        if closed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(of: AgentStreamEvent.self, bufferingPolicy: .bufferingOldest(capacity))
        // Registered before the request so events sent right after the response are never missed.
        agentStreams.updateValue(AgentSubscription(continuation: continuation, capacity: capacity), forKey: agent)?.continuation.finish()
        let response: Response
        do {
            response = try await request(.agentSubscribe(AgentTarget(agentID: agent)))
        } catch {
            finishStream(agent, continuation)
            throw error
        }
        switch response {
        case .conversation(let snapshot):
            guard var subscription = agentStreams[agent], subscription.continuation == continuation else {
                // Replaced or ended while the response was in flight.
                continuation.finish()
                return (snapshot, stream)
            }
            // Events at or below the snapshot's seq are already in it; later ones held meanwhile are delivered now, in order.
            subscription.watermark = snapshot.seq
            let held = subscription.held
            subscription.held = []
            agentStreams[agent] = subscription
            for event in held { deliver(event, to: agent) }
            return (snapshot, stream)
        case .failure(let error):
            finishStream(agent, continuation)
            throw error
        default:
            finishStream(agent, continuation)
            throw ClientError.unexpectedResponse
        }
    }

    public func unsubscribe(agent: AgentID) async throws {
        agentStreams.removeValue(forKey: agent)?.continuation.finish()
        if case let .failure(error) = try await request(.agentUnsubscribe(AgentTarget(agentID: agent))) {
            throw error
        }
    }

    /// Ends `continuation`'s stream, and forgets it unless a newer subscription has replaced it.
    private func finishStream(_ agent: AgentID, _ continuation: AsyncStream<AgentStreamEvent>.Continuation) {
        continuation.finish()
        if let current = agentStreams[agent], current.continuation == continuation {
            agentStreams[agent] = nil
        }
    }

    public func close() {
        finishAll(with: ClientError.connectionClosed)
    }

    private func startReading() {
        let frames = connection.frames
        readerTask = Task.detached { [weak self] in
            do {
                for try await frame in frames {
                    // A frame or event we can't decode is skipped; only stream errors/EOF end the client.
                    guard let envelope = try? Envelope(frame: frame) else {
                        // An undecodable response must still fail its request rather than leave it hanging.
                        if let header = EnvelopeHeader(frame: frame), header.type == "res", let id = header.id {
                            await self?.fail(id, with: ClientError.unexpectedResponse)
                        }
                        continue
                    }
                    await self?.receive(envelope)
                }
                await self?.finishAll(with: ClientError.connectionClosed)
            } catch {
                await self?.finishAll(with: error)
            }
        }
    }

    private func receive(_ envelope: Envelope) {
        switch envelope {
        case let .response(id, response):
            pending.removeValue(forKey: id)?.resume(returning: response)
        case let .event(event):
            if case .dropped = eventsContinuation.yield(event) {
                // The consumer fell behind; better to drop the connection and resync than show stale state.
                finishAll(with: ClientError.eventBufferOverflow)
            }
        case let .stream(event):
            deliver(event, to: event.agentID)
        case .request, .terminalNotice:
            break
        }
    }

    /// Yields `event` once the subscription's watermark is known, dropping anything the snapshot (or an earlier event) covers.
    private func deliver(_ event: AgentStreamEvent, to agent: AgentID) {
        guard var subscription = agentStreams[agent] else { return }
        guard let watermark = subscription.watermark else {
            subscription.held.append(event)
            agentStreams[agent] = subscription
            if subscription.held.count > subscription.capacity { finishStream(agent, subscription.continuation) }
            return
        }
        guard event.seq > watermark else { return }
        subscription.watermark = event.seq
        agentStreams[agent] = subscription
        if case .dropped = subscription.continuation.yield(event) {
            // This consumer fell behind; end its stream so it resubscribes from a fresh snapshot.
            finishStream(agent, subscription.continuation)
        }
    }

    private func fail(_ id: UInt64, with error: any Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func finishAll(with error: any Error) {
        closed = true
        readerTask?.cancel()
        connection.cancel()
        let waiting = pending.values
        pending.removeAll()
        for continuation in waiting {
            continuation.resume(throwing: error)
        }
        eventsContinuation.finish()
        let streams = agentStreams.values
        agentStreams.removeAll()
        for subscription in streams {
            subscription.continuation.finish()
        }
    }
}
