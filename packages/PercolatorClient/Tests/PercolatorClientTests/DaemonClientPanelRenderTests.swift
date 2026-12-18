import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Panel pictures on the client (#1427, ADR 0052): a Mac with a drawer says `drawsPanels` in its hello, and each
/// `panel.render` push is answered with `panel.render.answer`; without a drawer the answer is an error.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientPanelRenderTests {
    private static let welcome = FakeRemoteDaemon.welcome()

    /// Welcomes the hello (recorded) and records every `panel.render.answer`, answering it `accepted`.
    private static func serve(
        _ server: LoopbackTransport, hellos: AsyncStream<Hello>.Continuation, answers: AsyncStream<PanelRenderAnswerParams>.Continuation
    ) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    switch try? Envelope(frame: frame) {
                    case let .request(id, .hello(hello))?:
                        hellos.yield(hello)
                        try await server.send(Envelope.response(id: id, .welcome(welcome)).frame())
                    case let .request(id, .panelRenderAnswer(answer))?:
                        answers.yield(answer)
                        try await server.send(Envelope.response(id: id, .accepted).frame())
                    default: continue
                    }
                }
            } catch {}
        }
    }

    private static func render() throws -> PanelRender {
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
        return PanelRender(token: "t1", tree: tree, width: 300, height: 200, appearance: .dark)
    }

    private static func connect(
        kind: ClientKind, drawer: PanelPictures.Draw?
    ) async throws -> (DaemonClient, Hello, LoopbackTransport, AsyncStream<PanelRenderAnswerParams>, Task<Void, Never>) {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let hellos = AsyncStream<Hello>.makeStream()
        let answers = AsyncStream<PanelRenderAnswerParams>.makeStream()
        let server = serve(serverEnd, hellos: hellos.continuation, answers: answers.continuation)
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: kind, panelDrawer: drawer)
        var iterator = hellos.stream.makeAsyncIterator()
        let hello = try #require(await iterator.next())
        return (client, hello, serverEnd, answers.stream, server)
    }

    @Test func aMacWithADrawerSaysSoAndAnswersEachRender() async throws {
        let drawer: PanelPictures.Draw = { render in
            PanelRenderAnswerParams(token: render.token, png: Data("\(render.width)x\(render.height) \(render.appearance.rawValue)".utf8))
        }
        let (client, hello, server, answers, serving) = try await Self.connect(kind: .mac, drawer: drawer)
        defer { serving.cancel() }
        #expect(hello.drawsPanels == true)
        try await server.send(Envelope.panelRender(try Self.render()).frame())
        var iterator = answers.makeAsyncIterator()
        let answer = try #require(await iterator.next())
        #expect(answer == PanelRenderAnswerParams(token: "t1", png: Data("300x200 dark".utf8)))
        await client.close()
    }

    @Test func noDrawerSaysNothingAndAnswersAnError() async throws {
        let (client, hello, server, answers, serving) = try await Self.connect(kind: .mac, drawer: nil)
        defer { serving.cancel() }
        #expect(hello.drawsPanels == nil)
        try await server.send(Envelope.panelRender(try Self.render()).frame())
        var iterator = answers.makeAsyncIterator()
        #expect(await iterator.next() == PanelRenderAnswerParams(token: "t1", error: PanelPictures.noDrawer))
        await client.close()
    }

    @Test func aRenderThisBuildCantReadIsAnsweredWithAnError() async throws {
        let drawer: PanelPictures.Draw = { PanelRenderAnswerParams(token: $0.token, png: Data([1])) }
        let (client, _, server, answers, serving) = try await Self.connect(kind: .mac, drawer: drawer)
        defer { serving.cancel() }
        let newer = #"{"type":"panel.render","payload":{"token":"t9","tree":{"panelAPI":1,"body":{"kind":"loading"}},"width":300,"height":200,"appearance":"sepia"}}"#
        try await server.send(Frame(kind: .control, payload: Data(newer.utf8)))
        var iterator = answers.makeAsyncIterator()
        #expect(await iterator.next() == PanelRenderAnswerParams(token: "t9", error: PanelPictures.unreadable))
        await client.close()
    }

    @Test func onlyAMacSaysItDraws() async throws {
        let drawer: PanelPictures.Draw = { PanelRenderAnswerParams(token: $0.token) }
        let (client, hello, _, _, serving) = try await Self.connect(kind: .ios, drawer: drawer)
        defer { serving.cancel() }
        #expect(hello.drawsPanels == nil)
        await client.close()
    }

    @Test func theInstalledDrawerIsTheDefault() {
        #expect(PanelPictures.draw == nil)
        PanelPictures.install(nil)
        #expect(PanelPictures.draw == nil)
    }
}
