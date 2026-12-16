import Foundation
import Testing
@testable import PercolatorProtocol

/// Panel refresh on the wire (204, #1418, ADR 0050): the panel tabs a connection shows (`session.visible`), the host's
/// per-panel refresh overrides (`HostSettings.panelRefresh`) and their setting key.
@Suite(.timeLimit(.minutes(1))) struct PanelRefreshWireTests {
    static let host = HostID(rawValue: "h")

    @Test func visiblePanelTabsArePinnedByGoldenJSONAndOmittedWhenNil() throws {
        let params = SessionVisibleParams(sessionIDs: [SessionID(host: Self.host, local: "s")], panelTabIDs: [PanelTabID(host: Self.host, local: "p")])
        let envelope = Envelope.request(id: 4, .sessionVisible(params))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"id":4,"method":"session.visible","params":{"panelTabIDs":["h:p"],"sessionIDs":["h:s"]},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
        let older = String(decoding: try PercolatorJSON.encoder().encode(SessionVisibleParams(sessionIDs: [])), as: UTF8.self)
        #expect(older == #"{"sessionIDs":[]}"#)
    }

    @Test func malformedPanelTabsReadAsNilAndKeepTheSessions() throws {
        for bad in [#""h:p""#, "7", "{}", #"["nohost"]"#] {
            let json = #"{"sessionIDs":["h:s"],"panelTabIDs":\#(bad)}"#
            let params = try PercolatorJSON.decoder().decode(SessionVisibleParams.self, from: Data(json.utf8))
            #expect(params.panelTabIDs == nil && params.sessionIDs == [SessionID(host: Self.host, local: "s")])
        }
    }

    @Test func refreshOverridesRoundTripAndDropUnknownModes() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelRefresh: ["prs": .always, "board": .paused])
        let json = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        #expect(json.contains(#""panelRefresh":{"board":"paused","prs":"always"}"#))
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(json.utf8)).panelRefresh == ["prs": .always, "board": .paused])

        let base = #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true"#
        let lossy = try PercolatorJSON.decoder().decode(
            HostSettings.self, from: Data((base + #","panelRefresh":{"a":"backoff","b":"sometimes","c":3}}"#).utf8))
        #expect(lossy.panelRefresh == ["a": .backoff])
        for bad in ["7", #""always""#, "[]"] {
            let settings = try PercolatorJSON.decoder().decode(HostSettings.self, from: Data((base + #","panelRefresh":\#(bad)}"#).utf8))
            #expect(settings.panelRefresh == nil && settings.xcslotShims)
        }
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data((base + "}").utf8)).panelRefresh == nil)
    }

    @Test func theSettingKeyNamesThePanel() {
        #expect(HostSettingKey.panelRefresh("prs") == "panels.refresh.prs")
        #expect(HostSettingKey.panelRefresh(fromKey: "panels.refresh.my.panel") == "my.panel")
        #expect(HostSettingKey.panelRefresh(fromKey: "panels.refresh.") == nil)
        #expect(HostSettingKey.panelRefresh(fromKey: "panels.prs.refresh") == nil)
    }
}
