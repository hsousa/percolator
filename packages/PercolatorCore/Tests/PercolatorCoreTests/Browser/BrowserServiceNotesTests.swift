import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The person's look at a page for notes (#1644): reads only, never a takeover, and a picture that matches its element.
extension BrowserServiceTests {
    private static let good = BrowserPageElementTests.good
    private static let picture = ["type": "image/png", "data": "AQID"]
    private static let point = PageElementQuery(x: 0.5, y: 0.5)

    private func loaded(_ rig: Rig) async throws {
        try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/"), origin: .person)
        rig.fake.reply(for: "element", ok: true, result: Self.good)
        rig.fake.reply(for: "capture", ok: true, result: Self.picture)
    }

    @Test func aNoteLookupReadsAndNeverTakesTheTabOver() async throws {
        try await withRig { rig in
            try await loaded(rig)
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/b"), origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
            let found = try await rig.service.lookUpNoteElement(BrowserNoteLookupParams(tabID: rig.tab, query: Self.point, hover: true))
            #expect(found.element?.selector == ["#save"] && found.view?.scrollY == 120.5 && found.superseded == nil)
            #expect(rig.fake.requests(op: "element").last?.args == ["x": "0.5", "y": "0.5", "hover": "true"])
            _ = try await rig.service.noteElement(Self.point, in: rig.tab)
            #expect(await rig.tabNow()?.agentActive == true)
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/c"), origin: .agent)
            #expect(rig.fake.requests(op: "cdp").isEmpty)
        }
    }

    @Test func aReplacedHoverIsNoError() async throws {
        try await withRig { rig in
            try await loaded(rig)
            rig.fake.reply(for: "element", ok: false, code: BrowserHostOp.superseded)
            let found = try await rig.service.lookUpNoteElement(BrowserNoteLookupParams(tabID: rig.tab, query: Self.point, hover: true))
            #expect(found == BrowserNoteFound(view: nil, superseded: true))
        }
    }

    @Test func nothingThereAndNoPage() async throws {
        try await withRig { rig in
            await expectCode(.invalidRequest) { _ = try await rig.service.noteElement(Self.point, in: rig.tab) }
            try await loaded(rig)
            rig.fake.reply(for: "element", ok: true, result: Self.good.merging(["found": "0"]) { $1 })
            let found = try await rig.service.lookUpNoteElement(BrowserNoteLookupParams(tabID: rig.tab, query: Self.point))
            #expect(found.element == nil && found.view?.width == 800)
            await expectCode(.notFound) { _ = try await rig.service.noteElement(Self.point, in: rig.tab) }
            rig.fake.reply(for: "element", ok: true, result: [:])
            await expectCode(.browserUnavailable) { _ = try await rig.service.lookUpNoteElement(BrowserNoteLookupParams(tabID: rig.tab, query: Self.point)) }
        }
    }

    /// Runs an add whose first capture is held, answers the element with `after` from then on, and lets it go on.
    private func noteElement(_ rig: Rig, after: [String: String]) async throws -> NotedElement {
        rig.fake.hang("capture")
        let adding = Task { try await rig.service.noteElement(Self.point, in: rig.tab) }
        #expect(await rig.until { rig.fake.requests(op: "capture").count == 1 })
        rig.fake.reply(for: "element", ok: true, result: Self.good.merging(after) { $1 })
        rig.fake.unhang("capture")
        let held = try #require(rig.fake.requests(op: "capture").first)
        rig.fake.sendReply(BrowserHostReply(id: held.id, ok: true, result: Self.picture))
        return try await adding.value
    }

    @Test func aScrollDuringTheCaptureTakesItAgain() async throws {
        try await withRig { rig in
            try await loaded(rig)
            let noted = try await noteElement(rig, after: ["sy": "300", "y": "0.7"])
            #expect(noted.view.scrollY == 300 && noted.element.y == 0.7 && noted.picture.data == Data([1, 2, 3]))
            #expect(rig.fake.requests(op: "capture").count == 2)
            #expect(rig.fake.requests(op: "element").last?.args["selector"] == ##"["#save"]"##, "after a scroll the point is over something else")
        }
    }

    /// Inside a scrolled list the page itself doesn't move.
    @Test func anElementThatMovesDuringTheCaptureTakesItAgain() async throws {
        try await withRig { rig in
            try await loaded(rig)
            let noted = try await noteElement(rig, after: ["y": "0.7"])
            #expect(noted.element.y == 0.7 && rig.fake.requests(op: "capture").count == 2)
        }
    }

    @Test func aMovedFragmentIsTheSamePage() async throws {
        try await withRig { rig in
            try await loaded(rig)
            let noted = try await noteElement(rig, after: ["url": "https://example.com/a#b"])
            #expect(noted.view.url == "https://example.com/a#b" && rig.fake.requests(op: "capture").count == 2)
        }
    }

    /// One that never holds still is noted as last seen.
    @Test func anElementThatIsGoneAfterwardsIsNotedAsItWas() async throws {
        try await withRig { rig in
            try await loaded(rig)
            let noted = try await noteElement(rig, after: ["found": "0"])
            #expect(noted.element.selector == ["#save"] && rig.fake.requests(op: "capture").count == BrowserService.maxCaptureAttempts)
        }
    }

    @Test func anotherPageDuringTheCaptureFails() async throws {
        try await withRig { rig in
            try await loaded(rig)
            await expectCode(.invalidRequest) { _ = try await noteElement(rig, after: ["url": "https://evil.test/"]) }
        }
    }

    @Test func queriesThatNameNothingAreRefused() throws {
        let bad = [
            PageElementQuery(), PageElementQuery(x: 0.5), PageElementQuery(x: .nan, y: 0), PageElementQuery(x: 0, y: 0, move: .parent),
            PageElementQuery(selector: []), PageElementQuery(selector: [""]),
            PageElementQuery(selector: Array(repeating: "a", count: BrowserPageElement.maxHops + 1)),
            PageElementQuery(selector: [String(repeating: "a", count: BrowserPageElement.maxSelector + 1)]),
        ]
        for query in bad { #expect(throws: ProtocolError.self, "\(query)") { try BrowserElementLookup(query) } }
        #expect(try BrowserElementLookup(PageElementQuery(selector: ["#a"])) == .selector(["#a"]))
        #expect(try BrowserElementLookup(PageElementQuery(selector: ["#a"], move: .parent)) == .parent(of: ["#a"]))
        #expect(try BrowserElementLookup(PageElementQuery(x: 0, y: 1, selector: ["#a"], move: .child)) == .child(of: ["#a"], under: .init(x: 0, y: 1)))
    }

    /// A popup's notes go to the agent whose tab opened it, unless the person did.
    @Test func aPopupTakesTheOpenersAgentUnlessThePersonOpenedIt() async throws {
        try await withRig { rig in
            let agent = AgentID(host: rig.tab.host, local: "a")
            let opener = try await rig.store.openBrowserTab(
                url: "https://o.test/", region: .side, in: rig.session.id, newID: BrowserTabID(host: rig.tab.host, local: "o"), openedBy: agent)
            try await rig.service.navigate(BrowserNavigateParams(tabID: opener, url: "https://o.test/"), origin: .person)
            for (url, origin) in [("https://p.test/", "person"), ("https://q.test/", "agent")] {
                rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.popup, tab: opener.local, data: ["url": url, "gesture": "true", "origin": origin]))
            }
            #expect(await rig.until { await rig.store.session(rig.session.id)?.browserTabs?.count == 4 })
            let tabs = await rig.store.session(rig.session.id)?.browserTabs ?? []
            #expect(tabs.first { $0.url == "https://p.test/" }?.openedBy == nil)
            #expect(tabs.first { $0.url == "https://q.test/" }?.openedBy == agent)
        }
    }
}
