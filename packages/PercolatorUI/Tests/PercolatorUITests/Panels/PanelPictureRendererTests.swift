#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The Mac's panel pictures (#1427, ADR 0052): the tab view drawn off-screen at the asked size and appearance, inert.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelPictureRendererTests {
    static func render(_ tree: PanelTree, width: Int = 400, height: Int = 300, appearance: PanelPictureAppearance = .light) -> PanelRender {
        PanelRender(token: "t", tree: tree, state: ["f": .string("all")], width: width, height: height, appearance: appearance)
    }

    static func listTree() throws -> PanelTree {
        try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"""
            {"panelAPI":1,
             "toolbar":[{"kind":"segmented","id":"f","value":"open","options":[{"value":"open","title":"Open"},{"value":"all","title":"All"}]},
                        {"kind":"button","title":"New","action":{"verb":"callback","id":"new"}}],
             "body":{"kind":"list","sections":[{"id":"s","title":"Mine","rows":[
                {"id":"r1","title":"Fix it","actions":[{"title":"Merge","action":{"verb":"callback","id":"merge"}}]}]}]}}
            """#.utf8))
    }

    /// Mean brightness 0...1 of a PNG.
    static func brightness(_ png: Data) throws -> Double {
        let bitmap = try #require(NSBitmapImageRep(data: png))
        var total = 0.0, count = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                total += colour.brightnessComponent
                count += 1
            }
        }
        return total / Double(max(count, 1))
    }

    @Test func aPictureIsAPNGOfTheAskedSizeAndNothingActs() async throws {
        let (png, source) = await PanelPictureRenderer.picture(Self.render(try Self.listTree()), clock: ContinuousClock())
        let data = try #require(png)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        #expect(bitmap.size == NSSize(width: 400, height: 300))
        #expect(bitmap.pixelsWide >= 400 && bitmap.pixelsWide * 3 == bitmap.pixelsHigh * 4)
        #expect(source.refused.isEmpty)
        #expect(source.session(PanelPictureSource.key.session)?.panelTabs?.first?.state == ["f": .string("all")])
    }

    @Test func aSizeOutOfRangeIsClampedOnTheMacToo() async throws {
        let render = Self.render(try Self.listTree(), width: 1_000_000, height: 1)
        let data = try #require(await PanelPictureRenderer.picture(render, clock: ContinuousClock()).png)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        #expect(bitmap.size == NSSize(width: PanelPictureRequest.sizeRange.upperBound, height: PanelPictureRequest.sizeRange.lowerBound))
    }

    @Test func darkIsDarkerThanLight() async throws {
        let tree = try Self.listTree()
        let light = try #require(await PanelPictureRenderer.picture(Self.render(tree), clock: ContinuousClock()).png)
        let dark = try #require(await PanelPictureRenderer.picture(Self.render(tree, appearance: .dark), clock: ContinuousClock()).png)
        #expect(try Self.brightness(dark) + 0.3 < Self.brightness(light))
    }

    /// #1659: a picture is taken once, so its Markdown is parsed as it draws, never a skeleton.
    @Test func markdownIsParsedForThePicture() async throws {
        let text = "# Title \(UUID().uuidString)\n\n- one\n- two"
        let before = MarkdownBlockCache.panels.mainThreadParses
        #expect(await PanelPictureRenderer.picture(Self.render(try PanelTabViewHostedTests.markdownTree(text)), clock: ContinuousClock()).png != nil)
        #expect(MarkdownBlockCache.panels.mainThreadParses > before)
        #expect(MarkdownBlockCache.panels.cached(text, linkingFiles: false)?.isEmpty == false)
    }

    /// #1663: a picture never fetches: its images show the box that asks.
    @Test func aRemoteImageDrawsItsBoxAndAsksForNothing() async throws {
        let tree = try PanelTabViewHostedTests.markdownTree("![a](https://x.example/a.png)")
        let drawn = await PanelPictureRenderer.picture(Self.render(tree), clock: ContinuousClock())
        #expect(drawn.png != nil && drawn.source.refused.isEmpty)
        #expect(try await drawn.source.panelView(session: PanelPictureSource.key.session, tab: PanelPictureSource.key.tab).imageHosts == [])
    }

    /// A detail's actions sit in a glass bar, which a capture leaves out with its symbols: pictures draw it plain (#1587).
    @Test func aDetailsActionsShow() async throws {
        func picture(_ actions: String) async throws -> NSBitmapImageRep {
            let tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"detail","text":"Body"\#(actions)}}"#)
            let png = try #require(await PanelPictureRenderer.picture(Self.render(tree), clock: ContinuousClock()).png)
            return try #require(NSBitmapImageRep(data: png))
        }
        let without = try await picture("")
        let with = try await picture(#","actions":[{"title":"Go now","action":{"verb":"callback","id":"go"}}]"#)
        var changed = 0
        // The top trailing corner, clear of the text.
        for x in with.pixelsWide / 2 ..< with.pixelsWide {
            for y in 0 ..< with.pixelsHigh / 6 where abs((with.colorAt(x: x, y: y)?.brightnessComponent ?? 0) - (without.colorAt(x: x, y: y)?.brightnessComponent ?? 0)) > 0.02 {
                changed += 1
            }
        }
        // The capsule, not only its text.
        #expect(changed > 4000, "only \(changed) pixels of the bar")
    }

    @Test func theAnswerCarriesTheTokenAndThePNG() async throws {
        let answer = await PanelPictureRenderer.draw(Self.render(try Self.listTree()))
        #expect(answer.token == "t" && answer.error == nil)
        #expect(answer.png.map { NSBitmapImageRep(data: $0) != nil } == true)
    }

    @Test func theInertSourceRefusesEveryAction() async throws {
        let source = PanelPictureSource(Self.render(try Self.listTree()))
        let key = PanelPictureSource.key
        await #expect(throws: ProtocolError.self) {
            try await source.actInPanel(session: key.session, tab: key.tab, input: .action(PanelVerb(verb: "copy"), rows: nil), key: nil)
        }
        await #expect(throws: ProtocolError.self) { try await source.setPanelState(session: key.session, tab: key.tab, state: [:]) }
        await #expect(throws: ProtocolError.self) { try await source.trustPanel(session: key.session, panel: "p", hash: "h") }
        await #expect(throws: ProtocolError.self) { try await source.refreshPanel(session: key.session, tab: key.tab) }
        await #expect(throws: ProtocolError.self) { _ = try await source.panelImage(session: key.session, tab: key.tab, url: "https://x.example/a.png") }
        await #expect(throws: ProtocolError.self) {
            try await source.setPanelImageHost(session: key.session, tab: key.tab, host: "x.example", allowed: true)
        }
        #expect(source.refused == ["act", "state", "trust", "refresh", "image", "imageHost"])
        #expect(!source.supports(method: "panel.act"))
        #expect(source.projects.isEmpty && source.linkGeneration == 0)
        #expect(source.session(SessionID(host: PanelPictureSource.host, local: "other")) == nil)
    }

    @Test func noCaptureOrATooLargeOneIsAnError() {
        #expect(PanelPictureRenderer.answer("t", png: nil) == PanelRenderAnswerParams(token: "t", error: "Couldn't capture the panel"))
        let large = Data(count: PanelRenderAnswerParams.maxPNGBytes + 1)
        #expect(PanelPictureRenderer.answer("t", png: large).error == "The picture is too large; ask for a smaller size")
        #expect(PanelPictureRenderer.answer("t", png: Data([1])) == PanelRenderAnswerParams(token: "t", png: Data([1])))
    }
}
#endif
