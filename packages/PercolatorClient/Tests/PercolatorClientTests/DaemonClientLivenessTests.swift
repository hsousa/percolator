import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A transport that answers `checkAlive` as told (#842), over a loopback.
private struct CheckedTransport: FrameTransport {
    let inner: LoopbackTransport
    let alive: Bool
    var frames: AsyncThrowingStream<Frame, any Error> { inner.frames }
    func start() async throws { try await inner.start() }
    func send(_ frame: Frame) async throws { try await inner.send(frame) }
    func cancel() { inner.cancel() }
    func checkAlive() async -> Bool { alive }
}

/// A link that doesn't override `checkAlive` (a test fake, a local link).
private struct BareLink: DaemonLink {
    let welcome = FakeRemoteDaemon.welcome()
    var events: AsyncStream<SequencedEvent> { AsyncStream { $0.finish() } }
    func request(_ request: Request) async throws -> Response { .accepted }
    func close() async {}
}

@Suite(.timeLimit(.minutes(1))) struct DaemonClientLivenessTests {
    @Test func aLinkThatCantTellSaysAlive() async {
        #expect(await BareLink().checkAlive())
    }

    private func link(alive: Bool?) async -> (DaemonClientLink, LoopbackTransport) {
        let (clientEnd, server) = LoopbackTransport.pair()
        let transport: any FrameTransport = alive.map { CheckedTransport(inner: clientEnd, alive: $0) } ?? clientEnd
        let client = await DaemonClient.open(transport: transport)
        return (DaemonClientLink(client: client, welcome: FakeRemoteDaemon.welcome()), server)
    }

    @Test func theLinkAsksItsTransport() async {
        let (dead, _) = await link(alive: false)
        #expect(await dead.checkAlive() == false)
        let (live, _) = await link(alive: true)
        #expect(await live.checkAlive())
    }

    @Test func aTransportThatCantGoSilentIsAlive() async {
        let (plain, _) = await link(alive: nil)
        #expect(await plain.checkAlive())
    }
}
