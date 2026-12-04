import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DaemonServerAdoptTests {
    private func makeServer() throws -> (DaemonServer, TempDir) {
        let temp = try TempDir()
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub())
        return (server, temp)
    }

    private func hello() throws -> Frame {
        try Envelope.request(id: 0, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))).frame()
    }

    @Test func adoptServesHelloAndDropsTheConnectionWhenItEnds() async throws {
        let (server, _) = try makeServer()
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        server.adopt(serverEnd)
        #expect(server.connectionCount == 1)

        var frames = clientEnd.frames.makeAsyncIterator()
        try await clientEnd.send(hello())
        let frame = try #require(try await frames.next())
        guard case .response(0, .welcome(_)) = try Envelope(frame: frame) else {
            Issue.record("expected welcome")
            return
        }
        #expect(serverEnd.startCount == 1)

        clientEnd.cancel()
        #expect(await waitFor { server.connectionCount == 0 })
        #expect(serverEnd.cancelCount >= 1)
        await server.stop()
    }

    /// #1257: a link the daemon closes as it stops says so, not that its peer hung up.
    @Test func stoppingLogsEachLinksCloseAsDaemonStopping() async throws {
        let temp = try TempDir()
        let lines = LinkLines()
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), linkSink: lines.sink)
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        server.adopt(serverEnd)
        var frames = clientEnd.frames.makeAsyncIterator()
        try await clientEnd.send(hello())
        _ = try #require(try await frames.next())

        await server.stop()
        #expect(lines.all.first?.hasSuffix("]: accepted") == true)
        #expect(lines.last?.hasSuffix("]: closed: daemon stopping") == true)
    }

    @Test func adoptAfterStopCancelsWithoutServing() async throws {
        let (server, _) = try makeServer()
        await server.stop()
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        server.adopt(serverEnd)
        #expect(serverEnd.cancelCount >= 1)
        #expect(serverEnd.startCount == 0)
        #expect(server.connectionCount == 0)

        try? await clientEnd.send(hello())
        var frames = clientEnd.frames.makeAsyncIterator()
        #expect(try await frames.next() == nil)
    }
}
