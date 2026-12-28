import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `panel.json`'s `capabilities` (#1478): a click (or a callback's `then`) runs a verb that reaches past the panel only when
/// the manifest declares it; approvals, the list, the catalog and checks carry what it declares; checks warn the author.
@Suite(.timeLimit(.minutes(1))) struct PanelCapabilityTests {
    typealias Rig = PanelServiceTests.Rig

    static func manifest(_ capabilities: String) -> String {
        #"{"panelAPI":1,"capabilities":\#(capabilities),"title":"Fake","run":"./run"}"#
    }

    /// One row with a web link, a terminal button, a copy button and a callback.
    static let tree = #"""
    {"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[
      {"id":"r1","title":"One","actions":[
        {"title":"Web","action":{"verb":"open.url","url":"https://example.com/1"}},
        {"title":"Sign in","action":{"verb":"terminal.run","command":"true"}},
        {"title":"Copy","action":{"verb":"copy","text":"one"}},
        {"title":"Go","action":{"verb":"callback","id":"go"}}]}]}]}}
    """#

    /// #1659: a link in Markdown needs what `open.url` needs.
    @Test(arguments: [("[]", false), (#"["open.url"]"#, true)])
    func aMarkdownLinkNeedsOpenURLDeclared(capabilities: String, opens: Bool) async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest(capabilities))
        try rig.write(#"{"panelAPI":1,"body":{"kind":"detail","text":"https://a.example","markdown":true}}"#, "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        let answer = await rig.handler.handle(.panelAct(PanelActParams(
            sessionID: rig.session.id, tabID: tab.id, input: .link(url: "https://a.example"), key: nil)))
        if opens {
            guard case .panelActed = answer else { Issue.record("refused: \(answer)"); return }
        } else {
            guard case .failure(let error) = answer else { Issue.record("opened: \(answer)"); return }
            #expect(error.message == "This panel doesn't declare open.url in panel.json's capabilities")
        }
    }

    static let web = PanelVerb(verb: "open.url", arguments: ["url": .string("https://example.com/1")])
    static let terminal = PanelVerb(verb: "terminal.run", arguments: ["command": .string("true")])
    static let go = PanelVerb(verb: "callback", arguments: ["id": .string("go")])

    private func opened(_ capabilities: String) async throws -> (Rig, PanelTab) {
        let rig = try await Rig.make()
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest(capabilities))
        try rig.write(Self.tree, "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        return (rig, tab)
    }

    private func click(_ rig: Rig, _ tab: PanelTab, _ verb: PanelVerb) async -> Response {
        await rig.handler.handle(.panelAct(PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: .action(verb, rows: nil), key: "k")))
    }

    private func failure(_ response: Response) -> ProtocolError? {
        guard case .failure(let error) = response else { return nil }
        return error
    }

    // MARK: - Manifest

    @Test func aManifestWithoutCapabilitiesOrWithABadListIsInvalid() throws {
        func failure(_ json: String) -> PanelManifestError? {
            do { _ = try PanelManifest.parse(Data(json.utf8)); return nil } catch { return error }
        }
        let missing = failure(#"{"panelAPI":1,"title":"T","run":"./run"}"#)
        #expect(missing == .invalid("panel.json needs capabilities: the verbs its buttons run, [] for none"))
        for bad in [#""open.url""#, "[1]", #"[""]"#, "{}"] {
            #expect(failure(#"{"panelAPI":1,"capabilities":\#(bad),"title":"T","run":"./run"}"#) == .invalid("panel.json's capabilities is a list of verb names"))
        }
        let tooMany = "[" + (0...32).map { #""v\#($0)""# }.joined(separator: ",") + "]"
        #expect(failure(#"{"panelAPI":1,"capabilities":\#(tooMany),"title":"T","run":"./run"}"#) != nil)
    }

    @Test func aManifestKeepsItsCapabilitiesAsWrittenAndAllowsOnlyKnownEffectfulVerbs() throws {
        let manifest = try PanelManifest.parse(Data(
            #"{"panelAPI":1,"capabilities":[" open.url ","terminal.run","open.url","copy","teleport"],"title":"T","run":"./run"}"#.utf8))
        #expect(manifest.capabilities == ["open.url", "terminal.run", "copy", "teleport"])
        #expect(manifest.allowed == [.openURL, .terminalRun])
        #expect(manifest.unknownCapabilities == ["teleport"])
        #expect(try PanelManifest.parse(Data(Self.manifest("[]").utf8)).allowed.isEmpty)
    }

    @Test func onlyVerbsThatReachPastThePanelNeedDeclaring() {
        let needing = Set(PanelCommand.Verb.allCases.filter(\.needsCapability))
        #expect(needing == [.sessionCreate, .sessionOpen, .openURL, .terminalRun, .agentPrompt, .composerInsert])
    }

    // MARK: - Clicks

    @Test func anUndeclaredVerbIsRefusedWithAFailedMarkAndRunsNothing() async throws {
        let (rig, tab) = try await opened(#"["open.url"]"#)
        defer { rig.f.temp.remove() }
        let refused = try #require(failure(await click(rig, tab, Self.terminal)))
        #expect(refused.code == .invalidRequest)
        #expect(refused.message == "This panel doesn't declare terminal.run in panel.json's capabilities")
        #expect((await rig.f.store.session(rig.session.id)?.terminals ?? []).isEmpty)
        let view = try await rig.view(tab)
        #expect(view.acts?["k"] == .failed("This panel doesn't declare terminal.run in panel.json's capabilities"))
    }

    @Test func aDeclaredVerbAndAnAlwaysAllowedOneRun() async throws {
        let (rig, tab) = try await opened(#"["open.url"]"#)
        defer { rig.f.temp.remove() }
        #expect(failure(await click(rig, tab, Self.web)) == nil)
        #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.map(\.url) == ["https://example.com/1"])
        let copied = await click(rig, tab, PanelVerb(verb: "copy", arguments: ["text": .string("one")]))
        #expect(copied == .panelActed(PanelActed(effect: .copy("one"))))
    }

    @Test func anEmptyListRefusesEveryEffectfulVerb() async throws {
        let (rig, tab) = try await opened("[]")
        defer { rig.f.temp.remove() }
        #expect(failure(await click(rig, tab, Self.web))?.message == "This panel doesn't declare open.url in panel.json's capabilities")
        #expect(await rig.f.store.session(rig.session.id)?.browserTabs == nil)
    }

    @Test func aCallbacksUndeclaredThenIsRefusedAfterItsTreeIsStored() async throws {
        let (rig, tab) = try await opened(#"["open.url"]"#)
        defer { rig.f.temp.remove() }
        let redrawn = Self.tree.replacingOccurrences(of: #"{"panelAPI":1,"#, with: #"{"panelAPI":1,"then":{"verb":"terminal.run","command":"true"},"#)
        try rig.write(redrawn, "callback.json")
        let refused = try #require(failure(await click(rig, tab, Self.go)))
        #expect(refused.message == "This panel doesn't declare terminal.run in panel.json's capabilities")
        #expect((await rig.f.store.session(rig.session.id)?.terminals ?? []).isEmpty)
        #expect(PanelFake.callbacks(in: rig.data) == 1)
    }

    // MARK: - What clients and agents see

    @Test func anApprovalTheListAndTheCatalogCarryTheDeclaredCapabilities() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder, manifest: Self.manifest(#"["terminal.run","open.url"]"#))
        let tab = try await rig.open()
        let approval = try #require(try await rig.view(tab) { $0.approval != nil }.approval)
        #expect(approval.capabilities == ["terminal.run", "open.url"])

        let listed = await rig.handler.handle(.panelList(PanelListParams(sessionID: rig.session.id)))
        guard case .panels(let list) = listed else { throw PanelServiceTests.Unexpected(response: listed) }
        #expect(list.first { $0.name == "prs" }?.capabilities == ["terminal.run", "open.url"])

        let catalog = await rig.handler.handle(.panelCatalog(PanelCatalogParams(projectID: rig.session.projectID)))
        guard case .panels(let panels) = catalog else { throw PanelServiceTests.Unexpected(response: catalog) }
        let entry = try #require(panels.first { $0.name == "prs" })
        #expect(entry.capabilities == ["terminal.run", "open.url"] && entry.approval?.capabilities == ["terminal.run", "open.url"])
    }

    @Test func growingTheCapabilitiesAfterApprovalAsksAgain() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder, manifest: Self.manifest(#"["open.url"]"#))
        try rig.write(PanelFake.tree("Approved"), "out.json")
        let tab = try await rig.open()
        let hash = try #require(try await rig.view(tab) { $0.approval != nil }.approval?.hash)
        #expect(await rig.trust(hash) == .accepted)
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }

        try Data(Self.manifest(#"["open.url","terminal.run"]"#).utf8).write(to: rig.projectFolder.appending(path: PanelManifest.fileName))
        rig.watching.fire(in: rig.projectPanels)
        let asked = try await rig.view(tab) { $0.approval != nil }
        #expect(asked.approval?.changed == true && asked.approval?.capabilities == ["open.url", "terminal.run"])
    }

    @Test func aCheckAndTheLastRunWarnAboutUndeclaredVerbsAndUnknownNames() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest(#"["open.url","teleport"]"#))
        let withThen = Self.tree.replacingOccurrences(of: #"{"panelAPI":1,"#, with: #"{"panelAPI":1,"then":{"verb":"agent.prompt","text":"hi"},"#)
        try rig.write(withThen, "out.json")
        let response = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs")))
        guard case .panelChecked(let checked) = response else { throw PanelServiceTests.Unexpected(response: response) }
        let expected = [
            "panel.json's capabilities names teleport, which this Percolator has no verb for",
            "The tree runs agent.prompt, which panel.json's capabilities doesn't declare: clicking it fails",
            "The tree runs terminal.run, which panel.json's capabilities doesn't declare: clicking it fails",
        ]
        #expect(checked.warnings == expected)

        let catalog = await rig.handler.handle(.panelCatalog(PanelCatalogParams()))
        guard case .panels(let panels) = catalog else { throw PanelServiceTests.Unexpected(response: catalog) }
        #expect(panels.first { $0.name == "prs" }?.lastRun?.warnings == expected)
    }

    @Test func aCleanCheckHasNoWarnings() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: Self.manifest(#"["open.url","terminal.run"]"#))
        try rig.write(Self.tree, "out.json")
        let response = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs")))
        guard case .panelChecked(let checked) = response else { throw PanelServiceTests.Unexpected(response: response) }
        #expect(checked.tree != nil && checked.warnings == nil)
    }
}
