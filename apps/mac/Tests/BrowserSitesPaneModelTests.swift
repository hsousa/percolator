import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSitesPaneModelTests {
    typealias Choice = BrowserSitesPaneModel.ProjectChoice

    static let demo = Choice(name: "demo", path: "/work/demo")
    static let other = Choice(name: "other", path: "/work/other")

    @MainActor final class Rig {
        var grants: [String: [BrowserSiteGrant]] = [
            "/work/demo": [BrowserSiteGrant(site: "b.com", decision: .deny), BrowserSiteGrant(site: "a.com", decision: .allow)],
            "/work/other": [BrowserSiteGrant(site: "c.com", decision: .allow)],
        ]
        var loads: [String] = []
        var revoked: [(String, String)] = []
        var cleared: [(String, String)] = []
        var persisted: Bool?
        var loadFailure: (any Error)?
        var clearGate: CheckedContinuation<Void, Never>?
        var holdClear = false
        var revokeFailure: (any Error)?
        var clearFailure: (any Error)?

        func model(remembered: String? = nil) -> BrowserSitesPaneModel {
            BrowserSitesPaneModel(
                remembered: remembered,
                load: { [unowned self] path in
                    loads.append(path)
                    if let loadFailure { throw loadFailure }
                    return BrowserSiteGrantList(grants: grants[path] ?? [], persisted: persisted)
                },
                revoke: { [unowned self] path, site in
                    if let revokeFailure { throw revokeFailure }
                    revoked.append((path, site))
                    grants[path]?.removeAll { $0.site == site }
                },
                clear: { [unowned self] path, site in
                    if holdClear { await withCheckedContinuation { clearGate = $0 } }
                    if let clearFailure { throw clearFailure }
                    cleared.append((path, site))
                }
            )
        }
    }

    @Test func loadsTheFirstProjectsGrantsSortedBySite() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo, Self.other])
        #expect(model.selected == "/work/demo")
        await model.reload()
        #expect(model.grants.map(\.site) == ["a.com", "b.com"])
        #expect(model.phase == .loaded)
        #expect(BrowserSitesPaneModel.decisionText(.allow) == "Allowed")
        #expect(BrowserSitesPaneModel.decisionText(.deny) == "Blocked")
    }

    @Test func aRememberedProjectStaysWhileItExists() {
        let rig = Rig()
        let model = rig.model(remembered: "/work/other")
        model.update(projects: [Self.demo, Self.other])
        #expect(model.selected == "/work/other")
        let gone = rig.model(remembered: "/work/missing")
        gone.update(projects: [Self.demo, Self.other])
        #expect(gone.selected == "/work/demo")
    }

    @Test func switchingProjectReloadsItsGrants() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo, Self.other])
        await model.reload()
        model.select("/work/other")
        #expect(model.grants.isEmpty)
        #expect(model.phase == .loading)
        await model.reload()
        #expect(model.grants.map(\.site) == ["c.com"])
        #expect(rig.loads == ["/work/demo", "/work/other"])
    }

    @Test func revokeRemovesTheRowAndCallsTheStore() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo])
        await model.reload()
        await model.revoke("a.com")
        #expect(model.grants.map(\.site) == ["b.com"])
        #expect(rig.revoked.map(\.1) == ["a.com"])
        #expect(rig.revoked.map(\.0) == ["/work/demo"])
    }

    @Test func aRefusedRevokeKeepsTheRowAndShowsTheError() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo])
        await model.reload()
        rig.revokeFailure = ProtocolError(code: .internalError, message: "no")
        await model.revoke("a.com")
        #expect(model.grants.map(\.site) == ["a.com", "b.com"])
        #expect(model.errorMessage != nil)
    }

    @Test func clearCallsTheStoreAndReportsTheResult() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo])
        await model.reload()
        await model.clearData("a.com")
        #expect(rig.cleared.map(\.1) == ["a.com"])
        #expect(model.clearOutcomes["a.com"] == .cleared)
        #expect(model.grants.count == 2)
        rig.clearFailure = ProtocolError(code: .browserUnavailable, message: "no host")
        await model.clearData("b.com")
        guard case .failed(let message)? = model.clearOutcomes["b.com"] else {
            Issue.record("no failure shown")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test func aFailedLoadIsAnErrorStateAndRetryRecovers() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo])
        rig.loadFailure = ProtocolError(code: .internalError, message: "down")
        await model.reload()
        guard case .failed = model.phase else {
            Issue.record("phase is \(model.phase)")
            return
        }
        rig.loadFailure = nil
        await model.reload()
        #expect(model.phase == .loaded)
        #expect(model.grants.count == 2)
    }

    @Test func noProjectsIsLoadedAndEmpty() {
        let model = Rig().model()
        model.update(projects: [])
        #expect(model.selected == nil)
        #expect(model.phase == .loaded)
        #expect(model.grants.isEmpty)
    }

    @Test func theUnsavedNoticeShowsOnlyWhenTheHostSaysDecisionsAreNotPersisted() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo])
        #expect(!model.showsUnsavedNotice)
        await model.reload()
        #expect(!model.showsUnsavedNotice)  // nil reads as persisted
        rig.persisted = true
        await model.reload()
        #expect(!model.showsUnsavedNotice)
        rig.persisted = false
        await model.reload()
        #expect(model.showsUnsavedNotice)
        await model.reload()  // survives another reload
        #expect(model.showsUnsavedNotice)
        rig.loadFailure = ProtocolError(code: .internalError, message: "blip")
        await model.reload()  // and a failed one
        #expect(model.showsUnsavedNotice)
        rig.loadFailure = nil
        rig.persisted = true
        await model.reload()
        #expect(!model.showsUnsavedNotice)
        #expect(BrowserSitesPaneModel.unsavedNotice.contains("can't be saved"))
    }

    @Test func ipv6LiteralsCannotBeClearedButIPv4AndNamesCan() {
        #expect(!BrowserSitesPaneModel.canClear("::1"))
        #expect(!BrowserSitesPaneModel.canClear("2001:db8::1"))
        #expect(BrowserSitesPaneModel.canClear("127.0.0.1"))
        #expect(BrowserSitesPaneModel.canClear("a.com"))
    }

    @Test func aSecondClearIsIgnoredWhileOneRunsAndAllowedAfter() async {
        let rig = Rig()
        let model = rig.model()
        model.update(projects: [Self.demo])
        await model.reload()
        rig.holdClear = true
        let first = Task { await model.clearData("a.com") }
        while rig.clearGate == nil { await Task.yield() }
        #expect(model.isClearing)
        await model.clearData("b.com")
        #expect(rig.cleared.isEmpty)
        #expect(model.clearOutcomes["b.com"] == nil)
        rig.holdClear = false
        rig.clearGate?.resume()
        await first.value
        #expect(!model.isClearing)
        #expect(rig.cleared.map(\.1) == ["a.com"])
        rig.clearFailure = ProtocolError(code: .browserUnavailable, message: "no host")
        await model.clearData("b.com")
        #expect(!model.isClearing)
        rig.clearFailure = nil
        await model.clearData("b.com")
        #expect(rig.cleared.map(\.1) == ["a.com", "b.com"])
    }

    @Test func publicSitesDefaultsToAllowAndFollowsTheHost() {
        #expect(BrowserSitesPaneModel.publicSites(nil) == .allow)
        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        #expect(BrowserSitesPaneModel.publicSites(settings) == .allow)
        settings.browserPublicSites = .ask
        #expect(BrowserSitesPaneModel.publicSites(settings) == .ask)
    }

    @Test func theWordingFollowsTheMode() {
        #expect(BrowserSitesPaneModel.emptyText(.ask).contains("first time it uses one"))
        #expect(BrowserSitesPaneModel.emptyText(.allow).contains("private"))
        #expect(BrowserSitesPaneModel.revokeHelp(.ask).contains("asks again"))
        #expect(BrowserSitesPaneModel.revokeHelp(.allow).contains("without asking"))
        #expect(BrowserSitesPaneModel.publicSitesFooter.contains("logged-in browser profile"))
        #expect(BrowserSitesPaneModel.publicSitesFooter.contains("always ask"))
    }

    @Test func wordingNeverSaysAllSiteDataAndNamesConsent() {
        #expect(!BrowserSitesPaneModel.clearTitle.lowercased().contains("all site data"))
        #expect(!BrowserSitesPaneModel.clearHelp(for: "a.com").lowercased().contains("all site data"))
        #expect(BrowserSitesPaneModel.clearHelp(for: "a.com").contains("a.com"))
        #expect(BrowserSitesPaneModel.clearHelp(for: "a.com").contains("for every project"))
        #expect(BrowserSitesPaneModel.clearHelp(for: "a.com").contains("shared browser profile"))
        #expect(BrowserSitesPaneModel.clearHelp(for: "a.com").contains("Other sites are not touched."))
        #expect(BrowserSitesPaneModel.consentLine.contains("untrusted"))
    }
}
