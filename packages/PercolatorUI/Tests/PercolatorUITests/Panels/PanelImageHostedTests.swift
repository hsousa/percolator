#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Remote images of a detail, hosted (#1663): the gallery's page in every state at once, asked for once seen, kept across a
/// refresh. Clicks and ids are `PanelTabUITests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelImageHostedTests {
    static let key = PanelTabKey(session: PanelTabViewHostedTests.session, tab: PanelTabViewHostedTests.tab)

    /// Answers each image by its host's first word, as the gallery's page names them.
    @MainActor final class Source: PanelTabSource {
        var view: PanelView
        let still: Data
        let animated: Data
        private(set) var asked: [String] = []
        private(set) var acts: [PanelUserInput] = []
        private var views: AsyncStream<PanelView>.Continuation?

        init(_ view: PanelView) throws {
            self.view = view
            still = try PanelImagePictureTests.data(width: 300, height: 120)
            animated = try PanelImagePictureTests.data(width: 160, height: 90, frames: 3)
        }

        func emit(_ view: PanelView) { views?.yield(view) }
        var linkGeneration: Int { 0 }
        func supports(method: String) -> Bool { true }
        var reloadsPanelDetails: Bool { true }
        func session(_ id: SessionID) -> Session? { nil }
        var projects: [Project] { [] }
        func panelViews() -> AsyncStream<PanelView> {
            let (stream, continuation) = AsyncStream<PanelView>.makeStream()
            views = continuation
            return stream
        }
        func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView { view }
        func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {}
        func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {}
        func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed {
            acts.append(input)
            return PanelActed()
        }
        func trustPanel(session: SessionID, panel: String, hash: String) async throws {}
        func refreshPanel(session: SessionID, tab: PanelTabID) async throws {}
        func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {}

        func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage {
            asked.append(url)
            switch URL(string: url)?.host()?.split(separator: ".").first {
            case "loaded"?: return PanelImage(state: .loaded, data: still)
            case "animated"?: return PanelImage(state: .loaded, data: animated)
            case "broken"?: return PanelImage(state: .loaded, data: Data("no".utf8))
            case "loading"?: try await Task.sleep(for: .seconds(600)); throw CancellationError()
            default: return PanelImage(state: .failed, message: "Its server answered 404")
            }
        }
    }

    private static func view(_ tree: PanelTree, hosts: [String]?, at seconds: TimeInterval = 1) -> PanelView {
        var view = PanelView(sessionID: key.session, tabID: key.tab, tree: tree, updatedAt: Date(timeIntervalSince1970: seconds))
        view.imageHosts = hosts
        return view
    }

    private static func gallery() throws -> PanelTree {
        let page = try #require(try PanelGallery.pages().first { $0.id == "detail-images" })
        return try PercolatorJSON.decoder().decode(PanelTree.self, from: page.tree)
    }

    private func hosted(_ source: Source, width: CGFloat, height: CGFloat, animationsStart: Bool? = nil, _ check: (PanelTabModel, NSWindow) async throws -> Void) async throws {
        let model = PanelTabModel(key: Self.key, source: source)
        model.start()
        let window = TestWindow(width: width, height: height)
        window.contentView = NSHostingView(
            rootView: PanelTabView(model: model, onRemove: nil).environment(\.panelGeometry, .mac).environment(\.markdownParsesOnMiss, true)
                .environment(\.panelAnimationsStart, animationsStart))
        window.show()
        #expect(await waitUntil { model.phase == .live })
        try await check(model, window)
        window.close()
        await model.stop()
    }

    @Test(arguments: [900.0, 360.0]) func everyStateDrawsAndOnlyAllowedImagesAreAsked(width: Double) async throws {
        let hosts = ["animated.example", "failed.example", "loaded.example", "loading.example"]
        let source = try Source(Self.view(try Self.gallery(), hosts: hosts))
        try await hosted(source, width: width, height: 1600) { model, window in
            @MainActor func shown(_ url: String) throws -> PanelTabModel.ShownImage { model.shownImage(model.imageEntry(try #require(URL(string: url)))) }
            #expect(await waitUntil { source.asked.count == 4 })
            #expect(await waitUntil { model.imageEntry(URL(string: "https://loaded.example/coverage.png")!).pixelSize == CGSize(width: 300, height: 120) })
            #expect(await waitUntil { model.imageEntry(URL(string: "https://animated.example/drag.gif")!).pixelSize == CGSize(width: 160, height: 90) })
            #expect(try shown("https://asks.example/board.png") == .notAllowed(host: "asks.example"))
            #expect(try shown("https://loading.example/list.png") == .loading)
            #expect(try shown("https://failed.example/crash.png") == .failed("Its server answered 404"))
            #expect(try shown("http://refused.example/router.png") == .refused(nil))
            #expect(Set(source.asked).count == 4)
            // A refresh keeps them.
            source.emit(Self.view(try Self.gallery(), hosts: hosts, at: 2))
            #expect(await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) })
            await runMainLoop(for: 0.1)
            #expect(source.asked.count == 4)
            #expect(window.contentView?.fittingSize != nil)
        }
    }

    @Test func anImageBelowTheFoldIsAskedForOnceScrolledTo() async throws {
        let lines = Array(repeating: "A line of text.", count: 120).joined(separator: "\n\n")
        let tree = try PanelTabViewHostedTests.markdownTree("\(lines)\n\n![](https://loaded.example/a.png)")
        let source = try Source(Self.view(tree, hosts: ["loaded.example"]))
        try await hosted(source, width: 600, height: 300) { model, window in
            await runMainLoop(for: 0.2)
            #expect(source.asked.isEmpty)
            Self.scroll(window, toEnd: true)
            #expect(await waitUntil { source.asked == ["https://loaded.example/a.png"] })
            // Away and back: drawn from memory.
            let entry = model.imageEntry(try #require(URL(string: "https://loaded.example/a.png")))
            #expect(await waitUntil { entry.pixelSize != nil })
            Self.scroll(window, toEnd: false)
            await runMainLoop(for: 0.2)
            Self.scroll(window, toEnd: true)
            await runMainLoop(for: 0.2)
            #expect(source.asked.count == 1)
        }
    }

    private static func scroll(_ window: NSWindow, toEnd: Bool) {
        var views = window.contentView.map { [$0] } ?? []
        while let view = views.popLast() {
            if let scroll = view as? NSScrollView, let document = scroll.documentView, document.frame.height > scroll.contentSize.height {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: toEnd ? document.frame.height - scroll.contentSize.height : 0))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            views += view.subviews
        }
    }

    /// A click `x` and `y` points from the content's top leading corner.
    private static func click(_ window: NSWindow, x: CGFloat, y: CGFloat) async throws {
        let height = try #require(window.contentView).frame.height
        func event(_ type: NSEvent.EventType, after: TimeInterval) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + after,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        sendTrackedClick(down: try event(.leftMouseDown, after: 0), up: try event(.leftMouseUp, after: 0.05), to: window)
        await runMainLoop(for: 0.3)
    }

    private static func untitled(_ text: String) throws -> PanelTree {
        let body: JSONValue = .object(["kind": .string("detail"), "text": .string(text), "markdown": .bool(true)])
        return try PercolatorJSON.decoder().decode(PanelTree.self, from: PercolatorJSON.encoder().encode(JSONValue.object(["panelAPI": .number(1), "body": body])))
    }

    @Test func aClickOpensTheViewerOrFollowsTheLinkTheImageIs() async throws {
        let plain = try Source(Self.view(try Self.untitled("![](https://loaded.example/a.png)"), hosts: ["loaded.example"]))
        try await hosted(plain, width: 600, height: 400) { model, window in
            let entry = model.imageEntry(try #require(URL(string: "https://loaded.example/a.png")))
            #expect(await waitUntil { entry.pixelSize != nil })
            await runMainLoop(for: 0.1)
            try await Self.click(window, x: 100, y: 60)
            #expect(await waitUntil { window.attachedSheet != nil })
            #expect(plain.acts.isEmpty)
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        let linked = try Source(Self.view(try Self.untitled("[![](https://loaded.example/a.png)](https://ci.example/1)"), hosts: ["loaded.example"]))
        try await hosted(linked, width: 600, height: 400) { model, window in
            let entry = model.imageEntry(try #require(URL(string: "https://loaded.example/a.png")))
            #expect(await waitUntil { entry.pixelSize != nil })
            await runMainLoop(for: 0.1)
            try await Self.click(window, x: 100, y: 60)
            #expect(await waitUntil { linked.acts == [.link(url: "https://ci.example/1")] })
            #expect(window.attachedSheet == nil)
        }
    }

    /// Reduce Motion: the first frame waits under Play, in the image's middle (160 x 90 inside the detail's padding).
    @Test func anAnimationWaitsForPlayWhereNoneStarts() async throws {
        let source = try Source(Self.view(try Self.untitled("![](https://animated.example/a.gif)"), hosts: ["animated.example"]))
        try await hosted(source, width: 600, height: 400, animationsStart: false) { model, window in
            let entry = model.imageEntry(try #require(URL(string: "https://animated.example/a.gif")))
            #expect(await waitUntil { entry.pixelSize != nil })
            await runMainLoop(for: 0.1)
            let padding = PanelGeometry.mac.detailPadding
            try await Self.click(window, x: padding + 80, y: padding + 45)
            #expect(window.attachedSheet == nil, "Play opened the viewer")
        }
    }

    @Test func dataThatIsNoPictureShowsAsFailed() async throws {
        let source = try Source(Self.view(try PanelTabViewHostedTests.markdownTree("![](https://broken.example/a.png)"), hosts: ["broken.example"]))
        try await hosted(source, width: 600, height: 400) { model, _ in
            let entry = model.imageEntry(try #require(URL(string: "https://broken.example/a.png")))
            #expect(await waitUntil { model.shownImage(entry) == .failed(nil) })
        }
    }

    @Test func anOlderDaemonsImagesStayLinks() async throws {
        let source = try Source(Self.view(try PanelTabViewHostedTests.markdownTree("![a](https://loaded.example/a.png)"), hosts: nil))
        try await hosted(source, width: 600, height: 400) { _, _ in
            await runMainLoop(for: 0.2)
            #expect(source.asked.isEmpty)
        }
    }
}
#endif
