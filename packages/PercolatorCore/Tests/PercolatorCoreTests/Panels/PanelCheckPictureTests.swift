import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `panel.check` with a `screenshot` (#1427, ADR 0052): a good run's tree goes to a Mac app for a picture through
/// `RequestHandler`; a missing picture is a reason, never an error, and a failed run asks nothing.
@Suite(.timeLimit(.minutes(1))) struct PanelCheckPictureTests {
    typealias Rig = PanelServiceTests.Rig

    private func check(_ rig: Rig, screenshot: PanelPictureRequest?, state: [String: JSONValue]? = nil) async throws -> PanelCheckResult {
        let params = PanelCheckParams(sessionID: rig.session.id, panel: "prs", state: state, screenshot: screenshot)
        let response = await rig.handler.handle(.panelCheck(params))
        guard case .panelChecked(let check) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return check
    }

    /// A Mac connection whose every ask is answered through `rig.handler` with `answer(render)`; records the asks.
    private func addMac(_ rig: Rig, answer: @escaping @Sendable (PanelRender) -> PanelRenderAnswerParams) async -> PanelRenderersTests.Outbox {
        let outbox = PanelRenderersTests.Outbox()
        let mac = UUID(), handler = rig.handler
        await rig.panels.renderers.add(mac, isLocal: true) { render in
            try await outbox.send(render)
            Task { _ = await handler.handle(.panelRenderAnswer(answer(render)), connection: mac, isRemote: false, scope: nil) }
        }
        return outbox
    }

    @Test func aGoodRunsTreeAndStateGoToTheMacAndItsPictureComesBack() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let outbox = await addMac(rig) { PanelRenderAnswerParams(token: $0.token, png: PanelRenderersTests.png) }
        let result = try await check(rig, screenshot: PanelPictureRequest(width: 500, appearance: .dark), state: ["q": .string("x")])
        #expect(result.picture == PanelRenderersTests.png && result.pictureProblem == nil)
        #expect(PanelFake.title(result.tree) == "One")
        let render = try #require(outbox.renders.first)
        #expect(PanelFake.title(render.tree) == "One" && render.state == ["q": .string("x")])
        #expect(render.width == 500 && render.appearance == .dark)
    }

    @Test func noMacIsAReasonNotAnErrorAndNoScreenshotAsksNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let missing = try await check(rig, screenshot: PanelPictureRequest())
        #expect(missing.error == nil && PanelFake.title(missing.tree) == "One")
        #expect(missing.picture == nil && missing.pictureProblem == PanelRenderers.Problem.noMac.message)
        let outbox = await addMac(rig) { PanelRenderAnswerParams(token: $0.token, png: PanelRenderersTests.png) }
        let plain = try await check(rig, screenshot: nil)
        #expect(plain.picture == nil && plain.pictureProblem == nil && outbox.renders.isEmpty)
    }

    @Test func aMacThatCantDrawIsAReason() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        _ = await addMac(rig) { PanelRenderAnswerParams(token: $0.token, error: "no window") }
        let result = try await check(rig, screenshot: PanelPictureRequest())
        #expect(result.picture == nil && result.pictureProblem == "The Mac app couldn't draw it: no window")
    }

    @Test func aFailedRunAsksForNoPicture() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("2", "status")
        let outbox = await addMac(rig) { PanelRenderAnswerParams(token: $0.token, png: PanelRenderersTests.png) }
        let result = try await check(rig, screenshot: PanelPictureRequest())
        #expect(result.error != nil && result.picture == nil && result.pictureProblem == nil && outbox.renders.isEmpty)
    }

    @Test func anAnswerForNoAskIsRefusedAndABareHandlerHasNoRenderers() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let response = await rig.handler.handle(
            .panelRenderAnswer(PanelRenderAnswerParams(token: "t", png: PanelRenderersTests.png)), connection: UUID(), isRemote: false, scope: nil)
        guard case .failure(let error) = response else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
        #expect(rig.handler.panelRenderers != nil)
    }
}
