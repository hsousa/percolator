import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `browser.setKeepAwake|sleepPicture` (#1666): the person's alone.
@Suite(.timeLimit(.minutes(1))) struct BrowserSleepRoutingTests {
    @Test func thePersonKeepsATabAwakeAndToolsCannot() async throws {
        let rig = try await BrowserRequestRoutingTests.Rig.make()
        let keep = Request.browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: rig.tab, keepAwake: true))
        for request in [keep, .browserSleepPicture(rig.target)] {
            for refused in [await rig.scoped(request), await rig.unverified(request)] {
                guard case .failure = refused else { Issue.record("\(request.method) went through"); continue }
            }
        }
        func keepsAwake() async -> Bool? { await rig.f.store.session(rig.session.id)?.browserTabs?.first?.keepAwake }
        #expect(await keepsAwake() == nil)
        #expect(await rig.person(keep) == .accepted)
        #expect(await keepsAwake() == true)
        #expect(await rig.person(.browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: rig.tab, keepAwake: false))) == .accepted)
        #expect(await keepsAwake() == nil)
        #expect(await rig.person(.browserSleepPicture(rig.target)) == .browserSleepPicture(BrowserSleepPicture(data: nil)))
        let ghost = BrowserTabID(host: ManagerFixture.host, local: "ghost")
        guard case .failure(let error) = await rig.person(.browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: ghost, keepAwake: true))) else {
            Issue.record("no such tab went through"); return
        }
        #expect(error.code == .notFound)
        await rig.teardown()
    }

    /// #1667: a page already in the background comes back at once, not with the next pass.
    @Test func keepAwakeBringsThePageBackAtOnce() async throws {
        let rig = try await BrowserRequestRoutingTests.Rig.make()
        func asks() -> [String?] { rig.fake.requests(op: BrowserHostOp.background).map { $0.args["on"] } }
        func keep(_ on: Bool) async -> Response { await rig.person(.browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: rig.tab, keepAwake: on))) }
        #expect(await keep(true) == .accepted)
        #expect(asks().isEmpty, "no page to bring back")
        _ = await rig.person(.browserReload(rig.target))
        #expect(await keep(false) == .accepted)
        #expect(asks().isEmpty)
        #expect(await keep(true) == .accepted)
        #expect(asks() == ["false"])
        await rig.teardown()
    }
}
