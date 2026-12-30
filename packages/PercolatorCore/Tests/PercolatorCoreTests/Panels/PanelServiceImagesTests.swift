import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `panel.image` and `panel.setImageHost` through `RequestHandler` (#1663, ADR 0071).
@Suite(.timeLimit(.minutes(1))) struct PanelServiceImagesTests {
    private static let markdown = #"{"panelAPI":1,"body":{"kind":"detail","title":"One","markdown":true,"text":"![a](https://x.example/a.png)"}}"#
    private static let asks = #"{"panelAPI":1,"capabilities":[],"title":"Fake","run":"./run","images":true}"#

    private struct Rig {
        let base: PanelServiceTests.Rig
        let web: PanelImageFetcherTests.Harness
        let tab: PanelTab

        static func make(manifest: String = PanelFake.manifest, tree: String = PanelServiceImagesTests.markdown, project: Bool = false) async throws -> Rig {
            let web = try PanelImageFetcherTests.Harness()
            let base = try await PanelServiceTests.Rig.make(imageFetcher: web.fetcher())
            try PanelFake.install(at: project ? base.projectFolder : base.hostFolder, manifest: manifest)
            try base.write(tree, "out.json")
            let tab = try await base.open()
            if project {
                let view = try await base.view(tab) { $0.approval != nil }
                #expect(await base.trust(try #require(view.approval?.hash)) == .accepted)
            }
            _ = try await base.view(tab) { $0.tree != nil && !$0.running }
            return Rig(base: base, web: web, tab: tab)
        }

        func ask(_ url: String) async -> Response {
            await base.handler.handle(.panelImage(PanelImageParams(sessionID: base.session.id, tabID: tab.id, url: url)))
        }

        func image(_ url: String) async throws -> PanelImage {
            let response = await ask(url)
            guard case .panelImage(let image) = response else { throw PanelServiceTests.Unexpected(response: response) }
            return image
        }

        func allow(_ label: String, _ allowed: Bool = true) async -> Response {
            await base.handler.handle(.panelSetImageHost(PanelImageHostParams(
                sessionID: base.session.id, tabID: tab.id, host: web.host(label), allowed: allowed)))
        }
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func aHostIsAskedOnlyOnceAllowedAndThenRemembered() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        for label in ["a", "b"] { rig.web.serve(rig.web.url(label)) }
        #expect(try await rig.base.view(rig.tab).imageHosts == [])
        #expect(try await rig.image(rig.web.url("a")).state == .notAllowed)
        #expect(rig.web.server.requests.isEmpty)

        #expect(await rig.allow("a") == .accepted)
        #expect(try await rig.base.view(rig.tab).imageHosts == [rig.web.host("a")])
        #expect(try await rig.image(rig.web.url("a")) == PanelImage(state: .loaded, data: rig.web.picture))
        // Another host asks for itself.
        #expect(try await rig.image(rig.web.url("b")).state == .notAllowed)
        #expect(await rig.allow("b") == .accepted)
        #expect(try await rig.image(rig.web.url("b")).state == .loaded)

        // Drawn again after a refresh: from memory.
        await rig.base.panels.rerun(PanelTabTarget(sessionID: rig.base.session.id, tabID: rig.tab.id), trigger: .reload)
        let view = try await rig.base.view(rig.tab) { !$0.running && $0.tree != nil }
        #expect(view.imageHosts == [rig.web.host("a"), rig.web.host("b")])
        #expect(try await rig.image(rig.web.url("a")).state == .loaded)
        #expect(rig.web.server.requests.count == 2)
        // The panel wasn't asked how: it declares no `images`.
        #expect(!PanelFake.events(in: rig.base.data).contains { $0["kind"] == .string("image") })
    }

    @Test func takingAHostBackStopsItsPicturesAtOnce() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        rig.web.serve(rig.web.url("a"))
        #expect(await rig.allow("a") == .accepted)
        #expect(try await rig.image(rig.web.url("a")).state == .loaded)
        let remove = PanelImageHostParams(panel: "prs", projectID: nil, host: rig.web.host("a"), allowed: false)
        #expect(await rig.base.handler.handle(.panelSetImageHost(remove)) == .accepted)
        #expect(try await rig.base.view(rig.tab).imageHosts == [])
        #expect(try await rig.image(rig.web.url("a")).state == .notAllowed)
        // Allowed again it is fetched again: its pictures were forgotten.
        #expect(await rig.allow("a") == .accepted)
        #expect(try await rig.image(rig.web.url("a")).state == .loaded)
        #expect(rig.web.server.requests.count == 2)
    }

    /// Four loads hold the slots: the fifth, of a host taken back while it waits, never reaches the network.
    @Test func aHostTakenBackEndsItsWaitingAndRunningLoads() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        for label in ["a", "b"] { #expect(await rig.allow(label) == .accepted) }
        let held = (0..<PanelImages.maxLoads).map { rig.web.url("b", "/\($0)") }
        for url in held { rig.web.server.route(url, .hang) }
        rig.web.serve(rig.web.url("a"))
        let running = held.map { url in Task { try await rig.image(url) } }
        #expect(await waitFor { rig.web.server.requests.count == held.count })
        let waiting = Task { try await rig.image(rig.web.url("a")) }
        let slots = await rig.base.panels.images.slots
        #expect(await waitFor { slots.queued == 1 })
        #expect(await rig.allow("a", false) == .accepted)
        #expect(await waitFor { slots.queued == 0 })
        #expect(await rig.allow("b", false) == .accepted)
        #expect(await waitFor { rig.web.server.stops == held.count })
        // Ends what an unfixed service leaves hanging.
        await rig.base.panels.stop()
        #expect(try await waiting.value.state == .notAllowed)
        for task in running { #expect(try await task.value.state == .notAllowed) }
        #expect(!rig.web.server.requestedURLs.contains(rig.web.url("a")))
    }

    @Test func aFailureIsTriedAgainAndARefusalSaysWhy() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        #expect(await rig.allow("a") == .accepted)
        #expect(await rig.allow("lan") == .accepted)
        rig.web.server.route(rig.web.url("a"), .page(status: 500, headers: [:], body: Data()))
        #expect(try await rig.image(rig.web.url("a")) == PanelImage(state: .failed, message: "Its server answered 500"))
        rig.web.serve(rig.web.url("a"))
        #expect(try await rig.image(rig.web.url("a")).state == .loaded)
        #expect(try await rig.image(rig.web.url("lan")) == PanelImage(state: .refused, message: PanelImageFetcher.privateMessage))
        #expect(try await rig.image("http://\(rig.web.host("a"))/i.png").state == .refused)
        #expect(try await rig.image("https://\(rig.web.host("a"))/" + String(repeating: "x", count: PanelImageParams.maxURLBytes)).state == .refused)
    }

    @Test func aPanelThatDeclaresImagesSaysHowToFetchThem() async throws {
        let rig = try await Rig.make(manifest: Self.asks)
        defer { rig.base.f.temp.remove() }
        // The host the panel names needs no permission of its own.
        rig.web.serve(rig.web.url("b", "/signed"))
        try rig.base.write(#"{"panelAPI":1,"image":{"url":"\#(rig.web.url("b", "/signed"))","headers":{"Authorization":"token s"}}}"#, "image.json")
        #expect(try await rig.image(rig.web.url("a")).state == .notAllowed)
        #expect(!PanelFake.events(in: rig.base.data).contains { $0["kind"] == .string("image") })
        #expect(await rig.allow("a") == .accepted)
        #expect(try await rig.image(rig.web.url("a")).state == .loaded)
        #expect(PanelFake.events(in: rig.base.data).last == .object(["kind": .string("image"), "url": .string(rig.web.url("a"))]))
        #expect(rig.web.server.requestedURLs == [rig.web.url("b", "/signed")])
        #expect(rig.web.server.requests.first?.value(forHTTPHeaderField: "Authorization") == "token s")
        // The run touched no view and no last run.
        #expect(PanelFake.title((try await rig.base.view(rig.tab)).tree) == nil)

        // A private address is refused from the panel too.
        try rig.base.write(#"{"panelAPI":1,"image":{"url":"\#(rig.web.url("lan"))"}}"#, "image.json")
        #expect(try await rig.image(rig.web.url("a", "/2")).state == .refused)
        try rig.base.write(Self.markdown, "image.json")
        #expect(try await rig.image(rig.web.url("a", "/3")).state == .failed)
    }

    @Test func onlyATabThatDrawsMarkdownAsks() async throws {
        let rig = try await Rig.make(tree: PanelFake.tree("One"))
        defer { rig.base.f.temp.remove() }
        #expect(await rig.allow("a") == .accepted)
        #expect(code(await rig.ask(rig.web.url("a"))) == .panelActionGone)
        let gone = PanelImageParams(sessionID: rig.base.session.id, tabID: PanelTabID(host: ManagerFixture.host, local: "x"), url: rig.web.url("a"))
        #expect(code(await rig.base.handler.handle(.panelImage(gone))) != nil)
        #expect(rig.web.server.requests.isEmpty)
    }

    /// A project's own panel keeps its hosts apart from a host panel of the same name, and they go with the project.
    @Test func aProjectPanelsHostsAreItsProjects() async throws {
        let rig = try await Rig.make(project: true)
        defer { rig.base.f.temp.remove() }
        #expect(await rig.allow("a") == .accepted)
        let project = rig.base.session.projectID
        #expect(try await rig.base.panels.catalog(project).first { $0.name == "prs" }?.imageHosts == [rig.web.host("a")])
        try PanelFake.install(at: rig.base.hostFolder)
        #expect(try await rig.base.panels.catalog(nil).first { $0.name == "prs" }?.imageHosts == [])
        // An agent isn't told.
        #expect(try await rig.base.panels.list(rig.base.session.id).first { $0.name == "prs" }?.imageHosts == nil)
        await rig.base.panels.forget(project: project)
        #expect(try await rig.base.panels.catalog(project).first { $0.name == "prs" }?.imageHosts == [])
    }

    @Test func aRequestNamesOnePanelAndARealHost() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        var both = PanelImageHostParams(panel: "prs", projectID: nil, host: "a.example", allowed: true)
        both.sessionID = rig.base.session.id
        both.tabID = rig.tab.id
        var none = both
        none.panel = nil
        none.tabID = nil
        let bad = PanelImageHostParams(panel: "prs", projectID: nil, host: "https://a.example", allowed: true)
        let path = PanelImageHostParams(panel: "../x", projectID: nil, host: "a.example", allowed: true)
        for params in [both, none, bad, path] {
            #expect(await code(rig.base.handler.handle(.panelSetImageHost(params))) != nil, "\(params)")
        }
        let unknown = PanelImageHostParams(panel: "prs", projectID: ProjectID(host: ManagerFixture.host, local: "x"), host: "a.example", allowed: true)
        #expect(await code(rig.base.handler.handle(.panelSetImageHost(unknown))) == .notFound)
        #expect(try await rig.base.view(rig.tab).imageHosts == [])
    }

    @Test func aCheckTriesTheImageEventWithoutShowingWhatItAnswers() async throws {
        let rig = try await Rig.make(manifest: Self.asks)
        defer { rig.base.f.temp.remove() }
        func check(_ url: String? = "https://x.example/a.png") async throws -> PanelCheckResult {
            var event: [String: JSONValue] = ["kind": .string("image")]
            event["url"] = url.map { .string($0) }
            return try await rig.base.panels.check(PanelCheckParams(sessionID: rig.base.session.id, panel: "prs", event: .object(event)))
        }
        try rig.base.write(#"{"panelAPI":1,"image":{"headers":{"Authorization":"token s"}}}"#, "image.json")
        let good = try await check()
        #expect(good.error == nil && good.tree == nil)
        #expect(try !String(decoding: JSONEncoder().encode(good), as: UTF8.self).contains("token s"))
        try rig.base.write(#"{"panelAPI":1,"image":7}"#, "image.json")
        #expect(try await check().error != nil)
        await #expect(throws: ProtocolError.self) { try await check(nil) }
        #expect(rig.web.server.requests.isEmpty)
    }

    @Test func aPanelThatDoesntDeclareImagesHasNoImageEventToCheck() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        let event: JSONValue = .object(["kind": .string("image"), "url": .string("https://x.example/a.png")])
        await #expect(throws: ProtocolError.self) {
            try await rig.base.panels.check(PanelCheckParams(sessionID: rig.base.session.id, panel: "prs", event: event))
        }
    }

    @Test func aTabThatNeverRanAllowsNothing() async throws {
        let web = try PanelImageFetcherTests.Harness()
        let base = try await PanelServiceTests.Rig.make(imageFetcher: web.fetcher())
        defer { base.f.temp.remove() }
        try PanelFake.install(at: base.hostFolder)
        let rig = Rig(base: base, web: web, tab: try await base.open())
        #expect(await code(rig.allow("a")) == .panelActionGone)
    }

    @Test func stoppingEndsAFetch() async throws {
        let rig = try await Rig.make()
        defer { rig.base.f.temp.remove() }
        rig.web.server.route(rig.web.url("a"), .hang)
        #expect(await rig.allow("a") == .accepted)
        let asked = Task { await rig.ask(rig.web.url("a")) }
        _ = await waitFor { !rig.web.server.requests.isEmpty }
        await rig.base.panels.stop()
        _ = await asked.value
        _ = await waitFor { rig.web.server.stops == 1 }
    }
}
