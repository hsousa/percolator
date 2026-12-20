import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What a client draws a panel tab with besides its tree (#1419, ADR 0050): the tab's title, symbol and badge (stored with
/// the session, so a hidden tab shows them), the view's folder and problem, and `panel.refresh`.
@Suite(.timeLimit(.minutes(1))) struct PanelTabFacetsTests {
    typealias Rig = PanelServiceTests.Rig

    static let manifest = #"{"panelAPI":1,"capabilities":[],"title":"Pull requests","symbol":"arrow.triangle.pull","run":"./run"}"#

    static func tree(_ title: String, badge: String?) -> String {
        let badgeJSON = badge.map { #","badge":{"text":"\#($0)","role":"attention"}"# } ?? ""
        return #"{"panelAPI":1\#(badgeJSON),"body":{"kind":"empty","title":"\#(title)"}}"#
    }

    private func storedTab(_ rig: Rig, _ tab: PanelTab) async throws -> PanelTab {
        try await rig.f.store.panelTab(tab.id, in: rig.session.id)
    }

    @Test func aRunNamesTheTabAndCarriesTheTreesBadgeAndAFailedRunKeepsIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest)
        try rig.write(Self.tree("One", badge: "3"), "out.json")
        let opened = try await rig.open()
        #expect(opened.title == nil && opened.badge == nil)
        let view = try await rig.view(opened) { $0.tree != nil && !$0.running }
        #expect(view.folder == rig.hostFolder.path && view.problem == nil)
        _ = try await waitFor { try await storedTab(rig, opened).badge != nil }
        let named = try await storedTab(rig, opened)
        #expect(named.title == "Pull requests" && named.symbol == "arrow.triangle.pull")
        #expect(named.badge == PanelBadge(text: "3", role: .attention))

        try rig.write("1", "status")
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: opened.id), trigger: .reload)
        _ = try await rig.view(opened) { $0.error != nil }
        #expect(try await storedTab(rig, opened).badge?.text == "3")

        try FileManager.default.removeItem(at: rig.data.appending(path: "status"))
        try rig.write(Self.tree("Two", badge: nil), "out.json")
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: opened.id), trigger: .reload)
        _ = try await rig.view(opened) { PanelFake.title($0.tree) == "Two" && !$0.running }
        #expect(try await waitFor { try await storedTab(rig, opened).badge == nil })
        #expect(try await storedTab(rig, opened).title == "Pull requests")
    }

    @Test func aNewerPanelNeedsNewerAndARemovedOneIsNotFoundUntilItIsBack() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":9,"title":"T","run":"./run"}"#)
        let tab = try await rig.open()
        let newer = try await rig.view(tab) { $0.error != nil }
        #expect(newer.problem == .needsNewer && newer.folder == rig.hostFolder.path)

        try FileManager.default.removeItem(at: rig.hostFolder)
        rig.watching.fire(in: rig.f.paths.panels)
        let gone = try await rig.view(tab) { $0.problem == .notFound }
        #expect(gone.folder == nil && gone.error != nil)

        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("Back"), "out.json")
        rig.watching.fire(in: rig.f.paths.panels)
        let back = try await rig.view(tab) { $0.tree != nil && !$0.running }
        #expect(back.problem == nil && back.error == nil && back.folder == rig.hostFolder.path)
    }

    @Test func aBrokenManifestIsAnErrorNotAProblem() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":1,"run":"./run"}"#)
        let tab = try await rig.open()
        let view = try await rig.view(tab) { $0.error != nil }
        #expect(view.problem == nil && view.folder == rig.hostFolder.path)
    }

    @Test func refreshRerunsTheTabAndAnUnknownTabIsNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        try rig.write(PanelFake.tree("Two"), "out.json")
        let target = PanelTabTarget(sessionID: rig.session.id, tabID: tab.id)
        #expect(await rig.handler.handle(.panelRefresh(target)) == .accepted)
        _ = try await rig.view(tab) { PanelFake.title($0.tree) == "Two" && !$0.running }
        let input = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
        #expect(input["event"] == .object(["kind": .string("reload")]))

        let unknown = PanelTabTarget(sessionID: rig.session.id, tabID: PanelTabID(host: rig.session.id.host, local: "nope"))
        guard case .failure(let error) = await rig.handler.handle(.panelRefresh(unknown)) else {
            Issue.record("refresh of an unknown tab answered")
            return
        }
        #expect(error.code == .notFound)
    }

    @Test func facetsOfAnUnknownTabOrSessionAreRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let unknown = PanelTabID(host: rig.session.id.host, local: "nope")
        await #expect(throws: ProtocolError.self) {
            try await rig.f.store.setPanelFacets(of: unknown, in: rig.session.id, title: "T", symbol: nil, badge: nil, setsBadge: true)
        }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.store.setPanelFacets(
                of: unknown, in: SessionID(host: rig.session.id.host, local: "gone"), title: "T", symbol: nil, badge: nil, setsBadge: true)
        }
    }
}
