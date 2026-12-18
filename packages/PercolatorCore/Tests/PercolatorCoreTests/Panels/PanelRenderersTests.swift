import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Which Mac draws a panel picture and how each ask ends (#1427, ADR 0052).
@Suite(.timeLimit(.minutes(1))) struct PanelRenderersTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    static func tree() throws -> PanelTree {
        try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"{"panelAPI":1,"body":{"kind":"loading"}}"#.utf8))
    }

    /// The renders sent on one connection.
    final class Outbox: Sendable {
        private let sent = Mutex<[PanelRender]>([])
        let fails: Bool
        init(fails: Bool = false) { self.fails = fails }
        var renders: [PanelRender] { sent.withLock { $0 } }
        var send: PanelRenderers.Send {
            { [self] render in
                if fails { throw CancellationError() }
                sent.withLock { $0.append(render) }
            }
        }
    }

    /// Starts an ask and waits until `outbox` got it.
    static func ask(
        _ renderers: PanelRenderers, outbox: Outbox, request: PanelPictureRequest = PanelPictureRequest()
    ) async throws -> (Task<Result<Data, PanelRenderers.Problem>, Never>, PanelRender) {
        let tree = try tree()
        let before = outbox.renders.count
        let task = Task { await renderers.picture(of: tree, state: ["q": .string("x")], request: request) }
        #expect(await waitFor { outbox.renders.count > before })
        return (task, try #require(outbox.renders.last))
    }

    @Test func noMacIsAClearProblem() async throws {
        let renderers = PanelRenderers(clock: ManualClock())
        let result = await renderers.picture(of: try Self.tree(), state: nil, request: PanelPictureRequest())
        #expect(result == .failure(.noMac))
        #expect(PanelRenderers.Problem.noMac.message == "No Mac app is connected to this host to draw it")
    }

    @Test func aLocalMacWinsOverAMoreRecentRemoteOneAndRecencyPicksAmongPeers() async {
        let renderers = PanelRenderers(clock: ManualClock())
        let (local1, local2, remote) = (UUID(), UUID(), UUID())
        await renderers.add(local1, isLocal: true, send: Outbox().send)
        await renderers.add(local2, isLocal: true, send: Outbox().send)
        await renderers.add(remote, isLocal: false, send: Outbox().send)
        #expect(await renderers.chosen() == local2)
        await renderers.heard(local1)
        await renderers.heard(remote)
        #expect(await renderers.chosen() == local1)
        await renderers.remove(local1)
        await renderers.remove(local2)
        #expect(await renderers.chosen() == remote)
        await renderers.heard(UUID())  // not a renderer: ignored
        #expect(await renderers.chosen() == remote)
    }

    @Test func theAnswerFromTheAskedConnectionBringsThePNGAndTheRenderCarriesTheAsk() async throws {
        let renderers = PanelRenderers(clock: ManualClock())
        let mac = UUID(), outbox = Outbox()
        await renderers.add(mac, isLocal: true, send: outbox.send)
        let (task, render) = try await Self.ask(renderers, outbox: outbox, request: PanelPictureRequest(width: 10, appearance: .dark))
        #expect(render.width == PanelPictureRequest.sizeRange.lowerBound && render.height == PanelPictureRequest.defaultHeight)
        #expect(render.appearance == .dark && render.state == ["q": .string("x")])
        try await renderers.answer(PanelRenderAnswerParams(token: render.token, png: Self.png), from: mac)
        #expect(await task.value == .success(Self.png))
        // Spent: a second answer is refused.
        await #expect(throws: ProtocolError.self) { try await renderers.answer(PanelRenderAnswerParams(token: render.token, png: Self.png), from: mac) }
    }

    @Test func anotherConnectionsAnswerIsRefusedAndEndsNothing() async throws {
        let clock = ManualClock()
        let renderers = PanelRenderers(clock: clock)
        let mac = UUID(), outbox = Outbox()
        await renderers.add(mac, isLocal: true, send: outbox.send)
        let (task, render) = try await Self.ask(renderers, outbox: outbox)
        await #expect(throws: ProtocolError.self) { try await renderers.answer(PanelRenderAnswerParams(token: render.token, png: Self.png), from: UUID()) }
        await #expect(throws: ProtocolError.self) { try await renderers.answer(PanelRenderAnswerParams(token: "guess", png: Self.png), from: mac) }
        try await renderers.answer(PanelRenderAnswerParams(token: render.token, png: Self.png), from: mac)
        #expect(await task.value == .success(Self.png))
    }

    @Test func aMacsErrorAndANonPNGAreProblems() async throws {
        let renderers = PanelRenderers(clock: ManualClock())
        let mac = UUID(), outbox = Outbox()
        await renderers.add(mac, isLocal: true, send: outbox.send)
        let (failed, first) = try await Self.ask(renderers, outbox: outbox)
        try await renderers.answer(PanelRenderAnswerParams(token: first.token, error: "no\nwindow"), from: mac)
        #expect(await failed.value == .failure(.failed("no window")))
        let (junk, second) = try await Self.ask(renderers, outbox: outbox)
        try await renderers.answer(PanelRenderAnswerParams(token: second.token, png: Data("GIF89a".utf8)), from: mac)
        #expect(await junk.value == .failure(.badPicture))
        let (empty, third) = try await Self.ask(renderers, outbox: outbox)
        try await renderers.answer(PanelRenderAnswerParams(token: third.token), from: mac)
        #expect(await empty.value == .failure(.failed("unknown error")))
        #expect(PanelRenderers.reason(String(repeating: "x", count: 500)).count == PanelRenderers.maxReasonLength + 1)
    }

    @Test func noAnswerTimesOutOnTheClock() async throws {
        let clock = ManualClock()
        let renderers = PanelRenderers(clock: clock, timeout: .seconds(10))
        let mac = UUID(), outbox = Outbox()
        await renderers.add(mac, isLocal: true, send: outbox.send)
        let (task, render) = try await Self.ask(renderers, outbox: outbox)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(10))
        #expect(await task.value == .failure(.timedOut))
        // A late answer finds nothing.
        await #expect(throws: ProtocolError.self) { try await renderers.answer(PanelRenderAnswerParams(token: render.token, png: Self.png), from: mac) }
    }

    @Test func theMacLeavingFailsItsAskAtOnceAndItIsNotChosenAgain() async throws {
        let renderers = PanelRenderers(clock: ManualClock())
        let mac = UUID(), outbox = Outbox()
        await renderers.add(mac, isLocal: true, send: outbox.send)
        let (task, _) = try await Self.ask(renderers, outbox: outbox)
        await renderers.remove(mac)
        #expect(await task.value == .failure(.disconnected))
        #expect(await renderers.picture(of: try Self.tree(), state: nil, request: PanelPictureRequest()) == .failure(.noMac))
    }

    @Test func aSendThatFailsIsUnreachable() async throws {
        let renderers = PanelRenderers(clock: ManualClock())
        await renderers.add(UUID(), isLocal: false, send: Outbox(fails: true).send)
        #expect(await renderers.picture(of: try Self.tree(), state: nil, request: PanelPictureRequest()) == .failure(.unreachable))
    }

    @Test func stopAndCancellationEndAnAsk() async throws {
        let renderers = PanelRenderers(clock: ManualClock())
        let outbox = Outbox()
        await renderers.add(UUID(), isLocal: true, send: outbox.send)
        let (cancelled, _) = try await Self.ask(renderers, outbox: outbox)
        cancelled.cancel()
        #expect(await cancelled.value == .failure(.stopping))
        let (stopped, _) = try await Self.ask(renderers, outbox: outbox)
        await renderers.stop()
        #expect(await stopped.value == .failure(.stopping))
        #expect(await renderers.picture(of: try Self.tree(), state: nil, request: PanelPictureRequest()) == .failure(.stopping))
    }
}
