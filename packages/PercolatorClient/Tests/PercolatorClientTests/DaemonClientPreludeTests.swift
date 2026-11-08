import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `DaemonClient.open` holds events that arrive before the first welcome (a pending pairing's result) for
/// `nextPreludeEvent()`; from the welcome on they go to `events`.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientPreludeTests {
    private static let welcome = FakeRemoteDaemon.welcome()
    private static let result = SequencedEvent(seq: 0, event: .pairingResult(PairingResult(id: "p1", outcome: .approved)))
    private static let later = SequencedEvent(seq: 1, event: .accountsUpdated([]))

    /// Answers each hello with `welcome`, after sending `before` (events) first.
    private static func serve(_ server: LoopbackTransport, before: [SequencedEvent] = [], after: [SequencedEvent] = []) -> Task<Void, Never> {
        Task {
            for event in before { try? await server.send(Envelope.event(event).frame()) }
            do {
                for try await frame in server.frames {
                    guard case let .request(id, .hello)? = try? Envelope(frame: frame) else { continue }
                    try await server.send(Envelope.response(id: id, .welcome(welcome)).frame())
                    for event in after { try await server.send(Envelope.event(event).frame()) }
                }
            } catch {}
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsBeforeTheWelcomeAreHeldAndNeverReachEvents() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, before: [Self.result], after: [Self.later])
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        #expect(try await client.nextPreludeEvent() == Self.result)
        let response = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        #expect(response == .welcome(Self.welcome))
        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == Self.later)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func preludeEventsLeftUnreadAreDroppedAtTheWelcome() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, before: [Self.result], after: [Self.later])
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == Self.later)
        // The prelude is over: waiting for one fails instead of hanging.
        await #expect(throws: ClientError.unexpectedResponse) { try await client.nextPreludeEvent() }
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func waitingForAPreludeEventFailsWhenTheConnectionCloses() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let waiting = Task { try await client.nextPreludeEvent() }
        try await Task.sleep(for: .milliseconds(50))
        serverEnd.cancel()
        await #expect(throws: ClientError.connectionClosed) { try await waiting.value }
        await #expect(throws: ClientError.connectionClosed) { try await client.nextPreludeEvent() }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingAPreludeWaitLeavesTheClientUsable() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let waiting = Task { try await client.nextPreludeEvent() }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(await !client.isClosed)
        // A later event is still delivered to the next wait.
        try await serverEnd.send(Envelope.event(Self.result).frame())
        #expect(try await client.nextPreludeEvent() == Self.result)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func heldEventsAreStillHandedOutAfterTheConnectionCloses() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        try await serverEnd.send(Envelope.event(Self.result).frame())
        serverEnd.cancel()
        // `events` finishes only once the client has processed the close (and so the event before it).
        for await _ in client.events {}
        #expect(await client.isClosed)
        #expect(try await client.nextPreludeEvent() == Self.result)
        await #expect(throws: ClientError.connectionClosed) { try await client.nextPreludeEvent() }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondWaiterReplacesTheFirst() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let first = Task { try await client.nextPreludeEvent() }
        while await !client.hasPreludeWaiter { await Task.yield() }
        let second = Task { try await client.nextPreludeEvent() }
        await #expect(throws: CancellationError.self) { try await first.value }
        try await serverEnd.send(Envelope.event(Self.result).frame())
        #expect(try await second.value == Self.result)
        await client.close()
    }

    /// A timed-out wait (cancelled) followed at once by a new one: the old cancellation never hits the new waiter.
    @Test(.timeLimit(.minutes(1)))
    func cancelThenWaitAgainIsSafe() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        var previous: [Task<SequencedEvent, any Error>] = []
        var last = Task { try await client.nextPreludeEvent() }
        for _ in 0..<200 {
            // The old wait's cancellation is still in flight when the new one starts.
            last.cancel()
            previous.append(last)
            last = Task { try await client.nextPreludeEvent() }
        }
        for task in previous {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        while await !client.hasPreludeWaiter { await Task.yield() }
        try await serverEnd.send(Envelope.event(Self.result).frame())
        #expect(try await last.value == Self.result)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFloodOfPreludeEventsClosesTheClient() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        for _ in 0...DaemonClient.preludeCapacity {
            try await serverEnd.send(Envelope.event(Self.result).frame())
        }
        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        #expect(await client.isClosed)
    }

    /// `connect(transport:)` keeps today's behaviour: nothing is held, an early event goes to `events`.
    @Test(.timeLimit(.minutes(1)))
    func connectDoesNotHoldEvents() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, before: [Self.result])
        defer { server.cancel() }
        let (client, welcome) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        #expect(welcome == Self.welcome)
        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == Self.result)
        await client.close()
    }
}
