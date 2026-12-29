import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Find in a page and the reload that ignores the cache, as the host hears them.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceFindTests {
    typealias Rig = BrowserServiceTests.Rig

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    @Test func aSearchGoesToTheHostAndItsAnswerComesBack() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            rig.fake.reply(for: BrowserHostOp.find, ok: true, result: ["count": "3", "active": "2"])
            #expect(try await rig.service.find(BrowserFindParams(tabID: rig.tab, text: "a b")) == BrowserFound(count: 3, active: 2))
            _ = try await rig.service.find(BrowserFindParams(tabID: rig.tab, text: "a b", back: true))
            _ = try await rig.service.find(BrowserFindParams(tabID: rig.tab, text: ""))
            let sent = rig.fake.requests(op: BrowserHostOp.find)
            #expect(sent.map(\.args) == [["text": "a b"], ["text": "a b", "back": "true"], ["text": ""]])
            #expect(sent.allSatisfy { $0.tab == rig.tab.local })
            #expect(await rig.tabNow()?.agentActive == true, "looking for text leaves the tab with its agent")
        }
    }

    @Test func aTabWithoutAPageOrABadAnswerFails() async throws {
        try await withRig { rig in
            let params = BrowserFindParams(tabID: rig.tab, text: "a")
            await BrowserServiceTests().expectCode(.invalidRequest) { _ = try await rig.service.find(params) }
            #expect(rig.fake.requests(op: BrowserHostOp.find).isEmpty)
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.reply(for: BrowserHostOp.find, ok: true, result: ["count": "x"])
            await BrowserServiceTests().expectCode(.browserUnavailable) { _ = try await rig.service.find(params) }
            var long = params
            long.text = String(repeating: "a", count: BrowserFindParams.maxTextBytes + 1)
            await BrowserServiceTests().expectCode(.invalidRequest) { _ = try await rig.service.find(long) }
        }
    }

    @Test func onlyAReloadThatIgnoresTheCacheSaysSo() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: rig.tab, ignoringCache: true), origin: .person)
            #expect(rig.fake.requests(op: BrowserHostOp.reload).map(\.args) == [["origin": "person"], ["origin": "person", "fresh": "true"]])
        }
    }

    /// The person's alone; an agent's tools read the page themselves.
    @Test func toolsAndUnverifiedCallersCannotSearch() async throws {
        let rig = try await BrowserRequestRoutingTests.Rig.make()
        let find = Request.browserFind(BrowserFindParams(tabID: rig.tab, text: "a"))
        for refused in [await rig.scoped(find), await rig.unverified(find)] {
            guard case .failure = refused else { Issue.record("went through"); continue }
        }
        await rig.teardown()
    }
}
