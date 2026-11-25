import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `BrowserService.clearSiteData` (#321): one `site.clear` host op, no tab, no CDP from the daemon.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceSiteDataTests {
    typealias Rig = BrowserServiceTests.Rig

    func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    func expectCode(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("expected ProtocolError \(code), got \(error)", sourceLocation: sourceLocation)
        }
    }

    func clears(_ rig: Rig) -> [BrowserHostRequest] { rig.fake.requests(op: BrowserHostOp.siteClear) }

    @Test func clearSendsOneSiteClearWithExactlyTheSite() async throws {
        try await withRig { rig in
            let before = await rig.store.session(rig.session.id)
            let sentBefore = rig.fake.requests.count
            try await rig.service.clearSiteData(project: "/p", site: "example.com")
            let sent = clears(rig)
            #expect(sent.count == 1)
            #expect(sent.first?.args == ["site": "example.com"])
            #expect(sent.first?.tab == nil)
            #expect(rig.fake.requests.count == sentBefore + 1, "nothing else went to the host")
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).allSatisfy { $0.args["id"]?.hasPrefix("site-data-") != true })
            #expect(await rig.store.session(rig.session.id) == before, "no layout or store change")
        }
    }

    @Test func aHostErrorIsSurfaced() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.siteClear, ok: false, code: "invalidRequest", message: "site.clear failed: cookies")
            do {
                try await rig.service.clearSiteData(project: "/p", site: "example.com")
                Issue.record("expected failure")
            } catch let error as ProtocolError {
                #expect(error.code == .invalidRequest)
                #expect(error.message.contains("site.clear failed: cookies"), "\(error.message)")
            }
            #expect(clears(rig).count == 1)
        }
    }

    @Test(arguments: [
        ("busy", "invalidRequest", "busy"),
        ("timed out", "invalidRequest", "site.clear timed out"),
        ("renderer", "invalidRequest", "site.clear failed: renderer crashed"),
    ]) func hostBusyAndTimeoutAreInvalidRequestWithTheHostText(_: String, code: String, message: String) async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.siteClear, ok: false, code: code, message: message)
            await expectErrorMessage(.invalidRequest, contains: message) {
                try await rig.service.clearSiteData(project: "/p", site: "example.com")
            }
            #expect(clears(rig).count == 1)
        }
    }

    @Test func anOutOfDateHostIsAClearInvalidRequest() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.siteClear, ok: false, code: "unknownOp", message: "unknown op site.clear")
            await expectErrorMessage(.invalidRequest, contains: "The browser host is out of date; reopen the browser tabs to update it") {
                try await rig.service.clearSiteData(project: "/p", site: "example.com")
            }
            #expect(clears(rig).count == 1)
        }
    }

    func expectErrorMessage(_ code: ProtocolError.Code, contains text: String, sourceLocation: SourceLocation = #_sourceLocation,
                            _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)", sourceLocation: sourceLocation)
            #expect(error.message.contains(text), "\(error.message)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("expected ProtocolError \(code), got \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test func aCancelledCallerIsBrowserUnavailable() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.siteClear)
            let result: Result<Void, any Error>? = await withTaskGroup(of: Result<Void, any Error>.self) { group in
                group.addTask {
                    do {
                        try await rig.service.clearSiteData(project: "/p", site: "example.com")
                        return .success(())
                    } catch {
                        return .failure(error)
                    }
                }
                #expect(await rig.until { clears(rig).count == 1 })
                group.cancelAll()
                return await group.next()
            }
            guard case .failure(let error)? = result, let protocolError = error as? ProtocolError else {
                Issue.record("expected a ProtocolError, got \(String(describing: result))")
                return
            }
            #expect(protocolError.code == .browserUnavailable)
            #expect(clears(rig).count == 1)
        }
    }

    /// ADR 0024: a private approval's site is an exact host, whose registrable site is broader.
    @Test(arguments: ["nas.tail123.ts.net", "a.b.lan", "db.corp.internal"])
    func aPrivateHostSiteIsCleared(site: String) async throws {
        try await withRig { rig in
            try await rig.service.clearSiteData(project: "/p", site: site)
            #expect(clears(rig).map(\.args) == [["site": site]])
        }
    }

    @Test func clearingLocalhostClearsItsAddressAliasToo() async throws {
        try await withRig { rig in
            try await rig.service.clearSiteData(project: "/p", site: "localhost")
            #expect(clears(rig).map(\.args) == [["site": "localhost"], ["site": "127.0.0.1"]])
        }
    }

    @Test func aSiteThatIsNotCanonicalIsRefusedWithoutHostTraffic() async throws {
        try await withRig { rig in
            for site in ["www.example.com", "EXAMPLE.com", "https://x", "", "example.com."] {
                await expectCode(.invalidRequest) { try await rig.service.clearSiteData(project: "/p", site: site) }
            }
            #expect(rig.fake.requests.isEmpty)
            #expect(rig.fake.launchCount == 0)
        }
    }

    @Test func withoutAHostAppItIsBrowserUnavailable() async throws {
        try await withRig { rig in
            let service = BrowserService(store: rig.store, hub: rig.hub, client: nil)
            await expectCode(.browserUnavailable) { try await service.clearSiteData(project: "/p", site: "example.com") }
        }
    }

    @Test func aLostHostIsBrowserUnavailable() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.siteClear)
            let result: Result<Void, any Error>? = await withTaskGroup(of: Result<Void, any Error>.self) { group in
                group.addTask {
                    do {
                        try await rig.service.clearSiteData(project: "/p", site: "example.com")
                        return .success(())
                    } catch {
                        return .failure(error)
                    }
                }
                #expect(await rig.until { clears(rig).count == 1 })
                rig.fake.crash()
                return await group.next()
            }
            guard case .failure(let error)? = result, let protocolError = error as? ProtocolError else {
                Issue.record("expected a ProtocolError, got \(String(describing: result))")
                return
            }
            #expect(protocolError.code == .browserUnavailable)
            #expect(clears(rig).count == 1, "nothing after the host was lost")
        }
    }

    @Test func aRunningAgentTabIsUntouched() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Runtime.evaluate", params: .object(["expression": .string("1")])))
            let agentCalls = rig.fake.requests(op: BrowserHostOp.cdp).count
            try await rig.service.clearSiteData(project: "/p", site: "a.test")
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == agentCalls)
            #expect(rig.fake.requests(op: BrowserHostOp.tabDestroy).isEmpty)
            #expect(await rig.service.hostTabCount == 1)
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    @Test func concurrentClearsAreBothSent() async throws {
        try await withRig { rig in
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await rig.service.clearSiteData(project: "/p", site: "one.test") }
                group.addTask { try await rig.service.clearSiteData(project: "/p", site: "two.test") }
                try await group.waitForAll()
            }
            #expect(Set(clears(rig).compactMap { $0.args["site"] }) == ["one.test", "two.test"])
            #expect(clears(rig).count == 2)
        }
    }

    @Test func theAgentCannotReachSiteClearThroughCdp() async throws {
        try await withRig { rig in
            for method in [
                "Storage.clearDataForOrigin", "Storage.getCookies", "Network.getAllCookies",
                "Network.deleteCookies", "Network.clearBrowserCookies", "Network.setCookie",
            ] {
                await expectCode(.invalidRequest) {
                    _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: method, params: .object([:])))
                }
            }
            #expect(clears(rig).isEmpty)
        }
    }
}
