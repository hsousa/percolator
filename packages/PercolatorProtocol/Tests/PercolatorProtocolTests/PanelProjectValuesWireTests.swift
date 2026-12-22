import Foundation
import Testing
@testable import PercolatorProtocol

/// #1516, protocol 222: a project's own values for host and bundled panels, apart from its own panels'.
@Suite(.timeLimit(.minutes(1))) struct PanelProjectValuesWireTests {
    private let project = ProjectID(host: HostID(rawValue: "h"), local: "p1")

    private func decode(_ text: String) throws -> PanelOverrides {
        try PercolatorJSON.decoder().decode(PanelOverrides.self, from: Data(text.utf8))
    }

    @Test func keysBuildAndParseApartFromTheProjectsOwnPanels() throws {
        let every = HostSettingKey.projectHostPanel(project, .every, "my.prs")
        #expect(every == "panels.project.p1.host.every.my.prs")
        let parsed = try #require(HostSettingKey.projectHostPanel(fromKey: every))
        #expect(parsed.project == "p1" && parsed.setting == .every && parsed.panel == "my.prs")
        let prop = HostSettingKey.projectHostPanelProp(project, "my.prs", "state")
        #expect(prop == "panels.project.p1.host.props.my.prs.state")
        #expect(HostSettingKey.projectHostPanel(fromKey: prop)?.panel == "my.prs.state")
        // Neither kind of key reads as the other, also with a project or panel called "host".
        #expect(HostSettingKey.projectPanel(fromKey: every) == nil && HostSettingKey.projectPanel(fromKey: prop) == nil)
        let own = HostSettingKey.projectPanel(ProjectID(host: project.host, local: "host"), .every, "host.every.x")
        #expect(HostSettingKey.projectHostPanel(fromKey: own) == nil && HostSettingKey.projectPanel(fromKey: own)?.project == "host")
        for bad in ["panels.project.p1.host", "panels.project.p1.host.every.", "panels.project..host.every.a", "panels.project.p1.host.often.a", "panels.every.a"] {
            #expect(HostSettingKey.projectHostPanel(fromKey: bad) == nil, "\(bad)")
        }
    }

    @Test func theHostTableDecodesLossilyAndNeverDropsTheRest() throws {
        let read = try decode(#"{"every":{"a":30},"host":{"refresh":{"a":"paused","b":"nope"},"every":{"a":60,"b":"x"},"props":{"a":{"x":1},"b":3},"host":{"every":{"a":1}}}}"#)
        #expect(read == PanelOverrides(
            every: ["a": 30], host: HostPanelOverrides(refresh: ["a": .paused], every: ["a": 60], props: ["a": ["x": .number(1)]])))
        #expect(try PercolatorJSON.decoder().decode(PanelOverrides.self, from: PercolatorJSON.encoder().encode(read)) == read)
        for bad in ["3", "[]", "null", #""x""#] { #expect(try decode(#"{"every":{"a":30},"host":\#(bad)}"#) == PanelOverrides(every: ["a": 30])) }
        // From before 222, and to one: no key.
        #expect(try decode(#"{"every":{"a":30}}"#).host == nil)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(PanelOverrides(every: ["a": 30])), as: UTF8.self).contains("host"))
        #expect(PanelOverrides(host: HostPanelOverrides()).isEmpty && !PanelOverrides(host: HostPanelOverrides(every: ["a": 60])).isEmpty)
    }

    @Test func theNearestValueThatFitsWins() {
        let prop = PanelProp(name: "limit", defaultValue: .number(10))
        #expect(prop.value(nearest: [.number(1), .number(5)]) == .number(1))
        #expect(prop.value(nearest: [.string("many"), .number(5)]) == .number(5))
        #expect(prop.value(nearest: [nil, .number(5)]) == .number(5))
        #expect(prop.value(nearest: [.string("many"), .string("few")]) == .number(10))
    }
}
