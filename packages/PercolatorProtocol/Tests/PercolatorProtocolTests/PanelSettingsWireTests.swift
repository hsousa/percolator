import Foundation
import Testing
@testable import PercolatorProtocol

/// Settings > Panels on the wire (213, #1429): `panel.catalog`, the catalog fields of `PanelInfo`, `panel.trust` by
/// project, the host panel overrides and their setting keys.
@Suite(.timeLimit(.minutes(1))) struct PanelSettingsWireTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p1")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func catalogRequestIsPinnedWithAndWithoutAProject() throws {
        let scoped = Envelope.request(id: 3, .panelCatalog(PanelCatalogParams(projectID: Self.project)))
        #expect(try json(scoped) == #"{"id":3,"method":"panel.catalog","params":{"projectID":"h:p1"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(scoped)) == scoped)
        let host = Envelope.request(id: 4, .panelCatalog(PanelCatalogParams()))
        #expect(try json(host) == #"{"id":4,"method":"panel.catalog","params":{},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(host)) == host)
        #expect(!ProtocolFeature.isSupported(method: "panel.catalog", byPeer: 212))
    }

    @Test func aCatalogInfoWithEveryNewFieldRoundTrips() throws {
        let at = Date(timeIntervalSince1970: 0)
        let info = PanelInfo(
            name: "prs", source: .project, folder: "/f", needsApproval: true, shadows: .bundled,
            refresh: PanelRefreshInfo(every: 30, hidden: .paused),
            lastRun: PanelLastRun(at: at, milliseconds: 12, error: PanelRunError(message: "m", at: at), stderr: "warn"),
            approval: PanelApproval(panel: "prs", path: "/f", hash: "ab", changed: true))
        let text = try json(info)
        #expect(text.contains(#""shadows":"bundled""#))
        #expect(text.contains(#""refresh":{"every":30,"hidden":"paused"}"#))
        #expect(text.contains(#""lastRun":{"at":"1970-01-01T00:00:00.000Z","error":{"at":"1970-01-01T00:00:00.000Z","message":"m"},"milliseconds":12,"stderr":"warn"}"#))
        #expect(text.contains(#""approval":{"changed":true,"hash":"ab","panel":"prs","path":"\/f"}"#) || text.contains(#""approval":{"changed":true,"hash":"ab","panel":"prs","path":"/f"}"#))
        #expect(try decode(PanelInfo.self, text) == info)
        let bare = try json(PanelInfo(name: "x", source: .host, folder: "/f"))
        for key in ["shadows", "refresh", "lastRun", "approval"] { #expect(!bare.contains(key)) }
    }

    @Test func malformedCatalogFieldsReadNilAndKeepTheRest() throws {
        let text = #"{"name":"x","folder":"/f","shadows":"nowhere","refresh":[1],"lastRun":{"milliseconds":3},"approval":"yes","props":{"a":1}}"#
        let info = try decode(PanelInfo.self, text)
        #expect(info.shadows == nil && info.refresh == nil && info.lastRun == nil && info.approval == nil)
        #expect(info.name == "x" && info.folder == "/f" && info.props == ["a": .number(1)])
        let older = try decode(PanelInfo.self, #"{"name":"x","folder":"/f"}"#)
        #expect(older.shadows == nil && older.refresh == nil && older.lastRun == nil && older.approval == nil)
    }

    @Test func refreshInfoReadsAnUnknownHiddenModeAsNil() throws {
        let info = try decode(PanelRefreshInfo.self, #"{"every":10,"hidden":"sometimes"}"#)
        #expect(info == PanelRefreshInfo(every: 10, hidden: nil))
        #expect(try json(PanelRefreshInfo(every: nil, hidden: .always)) == #"{"hidden":"always"}"#)
        let lastRun = try decode(PanelLastRun.self, #"{"at":"1970-01-01T00:00:00.000Z","milliseconds":"x","error":3,"stderr":4}"#)
        #expect(lastRun == PanelLastRun(at: Date(timeIntervalSince1970: 0)))
    }

    @Test func trustByProjectOmitsTheSessionAndAnOldRequestStillDecodes() throws {
        let params = PanelTrustParams(projectID: Self.project, panel: "prs", hash: "ab")
        #expect(try json(params) == #"{"hash":"ab","panel":"prs","projectID":"h:p1"}"#)
        #expect(try decode(PanelTrustParams.self, json(params)) == params)
        let old = try decode(PanelTrustParams.self, #"{"sessionID":"h:s","panel":"prs","hash":"ab"}"#)
        #expect(old.sessionID == SessionID(host: Self.host, local: "s") && old.projectID == nil && old.panel == "prs" && old.hash == "ab")
        let session = PanelTrustParams(sessionID: SessionID(host: Self.host, local: "s"), panel: "prs", hash: "ab")
        #expect(try json(session) == #"{"hash":"ab","panel":"prs","sessionID":"h:s"}"#)
    }

    @Test func hostOverridesDecodeLossilyPerEntry() throws {
        let base = #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true"#
        let text = base + #","panelEvery":{"a":30,"b":"x","c":1.5},"projectPanels":{"p1":{"refresh":{"a":"paused","b":"nope"},"every":{"a":5,"b":"x"}},"p2":3}}"#
        let settings = try decode(HostSettings.self, text)
        #expect(settings.panelEvery == ["a": 30])
        #expect(settings.projectPanels?["p1"] == PanelOverrides(refresh: ["a": .paused], every: ["a": 5]))
        #expect(settings.projectPanels?.keys.sorted() == ["p1"])
        #expect(try decode(HostSettings.self, json(settings)) == settings)
        for bad in ["7", "[]", #""x""#] {
            let lossy = try decode(HostSettings.self, base + #","panelEvery":\#(bad),"projectPanels":\#(bad)}"#)
            #expect(lossy.panelEvery == nil && lossy.projectPanels == nil && lossy.xcslotShims)
        }
        let none = try decode(HostSettings.self, base + "}")
        #expect(none.panelEvery == nil && none.projectPanels == nil)
        let noneJSON = try json(none)
        #expect(!noneJSON.contains("panelEvery") && !noneJSON.contains("projectPanels"))
        #expect(PanelOverrides().isEmpty && !PanelOverrides(every: ["a": 1]).isEmpty)
    }

    @Test func panelEveryKeyBuildsAndParses() {
        #expect(HostSettingKey.panelEvery("prs") == "panels.every.prs")
        #expect(HostSettingKey.panelEvery(fromKey: "panels.every.my.panel") == "my.panel")
        #expect(HostSettingKey.panelEvery(fromKey: "panels.every.") == nil)
        #expect(HostSettingKey.panelEvery(fromKey: "panels.refresh.prs") == nil)
    }

    @Test func projectPanelKeyBuildsAndParses() throws {
        #expect(HostSettingKey.projectPanel(Self.project, .refresh, "prs") == "panels.project.p1.refresh.prs")
        #expect(HostSettingKey.projectPanel(Self.project, .every, "my.panel") == "panels.project.p1.every.my.panel")
        let parsed = try #require(HostSettingKey.projectPanel(fromKey: "panels.project.p1.every.my.panel"))
        #expect(parsed.project == "p1" && parsed.setting == .every && parsed.panel == "my.panel")
        let refresh = try #require(HostSettingKey.projectPanel(fromKey: HostSettingKey.projectPanel(Self.project, .refresh, "prs")))
        #expect(refresh.project == "p1" && refresh.setting == .refresh && refresh.panel == "prs")
        #expect(HostSettingKey.projectPanel(fromKey: "panels.project.p1.prs") == nil)
        #expect(HostSettingKey.projectPanel(fromKey: "panels.project.p1.refresh") == nil)
        #expect(HostSettingKey.projectPanel(fromKey: "panels.project.p1.refresh.") == nil)
        #expect(HostSettingKey.projectPanel(fromKey: "panels.project..refresh.prs") == nil)
        #expect(HostSettingKey.projectPanel(fromKey: "panels.refresh.prs") == nil)
    }
}
