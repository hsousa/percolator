import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The `nonce` envelope (#515, ADR 0007): kept for `connectionNonce()`, first one wins; a wait ends with the client, a
/// cancellation or `within`'s limit; a ticket source sees it before the hello.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientNonceTests {
    private static let welcome = FakeRemoteDaemon.welcome()
    private static let nonce = String(repeating: "ab", count: PersonTicket.hexLength / 2)
    private static let other = String(repeating: "cd", count: PersonTicket.hexLength / 2)

    private static func send(_ nonce: String, on server: LoopbackTransport) async throws {
        try await server.send(Envelope.connectionNonce(ConnectionNonce(nonce: nonce)).frame())
    }

    /// Answers each hello with `welcome`, recording the hello.
    private static func serve(_ server: LoopbackTransport, hellos: AsyncStream<Hello>.Continuation) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    guard case let .request(id, .hello(hello))? = try? Envelope(frame: frame) else { continue }
                    hellos.yield(hello)
                    try await server.send(Envelope.response(id: id, .welcome(welcome)).frame())
                }
            } catch {}
        }
    }

    @Test func theFirstNonceIsKeptAndALaterOneIgnored() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        try await Self.send(Self.nonce, on: serverEnd)
        try await Self.send(Self.other, on: serverEnd)
        #expect(await client.connectionNonce() == Self.nonce)
        // The second has been read once a later frame is: still the first.
        let hellos = AsyncStream<Hello>.makeStream()
        let server = Self.serve(serverEnd, hellos: hellos.continuation)
        defer { server.cancel() }
        _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        #expect(await client.connectionNonce() == Self.nonce)
        await client.close()
    }

    @Test func aWaitEndsWithNilWhenTheClientCloses() async throws {
        let (clientEnd, _) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let waiting = Task { await client.connectionNonce() }
        #expect(await pollUntil { await client.nonceWaiterCount == 1 })
        await client.close()
        #expect(await waiting.value == nil)
        #expect(await client.connectionNonce() == nil)
    }

    @Test func aCancelledWaitEndsWithNil() async throws {
        let (clientEnd, _) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let waiting = Task { await client.connectionNonce() }
        #expect(await pollUntil { await client.nonceWaiterCount == 1 })
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(await client.nonceWaiterCount == 0)
        await client.close()
    }

    @Test func aWaitStartedAlreadyCancelledEndsWithNilAtOnce() async throws {
        let (clientEnd, _) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let gate = AsyncStream<Void>.makeStream()
        let waiting = Task {
            for await _ in gate.stream { break }
            return await client.connectionNonce()
        }
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(await client.nonceWaiterCount == 0)
        await client.close()
    }

    @Test func aBoundedWaitEndsWithNilAfterItsLimit() async throws {
        let (clientEnd, _) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let clock = ManualClock()
        let waiting = Task { await client.connectionNonce(within: .seconds(3), clock: clock) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3))
        #expect(await waiting.value == nil)
        await client.close()
    }

    @Test func aBoundedWaitReturnsTheNonceThatArrivesInTime() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let client = await DaemonClient.open(transport: clientEnd)
        let clock = ManualClock()
        let waiting = Task { await client.connectionNonce(within: .seconds(3), clock: clock) }
        await clock.waitForSleepers(1)
        try await Self.send(Self.nonce, on: serverEnd)
        #expect(await waiting.value == Self.nonce)
        await client.close()
    }

    /// `connect(transport:…ticketSource:)` asks the source after the nonce arrived and sends its ticket in the hello.
    @Test func theTicketSourceRidesTheHello() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let hellos = AsyncStream<Hello>.makeStream()
        let server = Self.serve(serverEnd, hellos: hellos.continuation)
        defer { server.cancel() }
        try await Self.send(Self.nonce, on: serverEnd)
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .mac) { client in
            await client.connectionNonce() == Self.nonce ? Self.other : nil
        }
        var received = hellos.stream.makeAsyncIterator()
        #expect(await received.next()?.personTicket == Self.other)
        await client.close()
    }
}
